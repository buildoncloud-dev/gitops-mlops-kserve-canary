#!/usr/bin/env bash
# Deploy: bridge the compose stack into the cluster, then hand the serving
# manifests to ArgoCD. This script never applies the InferenceService directly -
# GitOps owns it, which is the point of the POC.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

need kubectl envsubst python3

KCTX=(kubectl --context "kind-${KIND_CLUSTER}")

probe_host_gateway() {
  if [[ -n "${HOST_GATEWAY:-}" ]]; then printf '%s\n' "${HOST_GATEWAY}"; return 0; fi
  if [[ -s "${STATE_DIR}/host_gateway" ]]; then cat "${STATE_DIR}/host_gateway"; return 0; fi

  local script out gw
  script="$(cat "${ROOT}/scripts/lib/probe_gateway.py")"
  out=$(timeout 120 "${KCTX[@]}" run "gw-probe-$RANDOM" --rm -i --restart=Never \
        --image="${PYTHON_IMAGE}" --command -- \
        python -c "${script}" "${MLFLOW_PORT:-5000}" 172.18.0.1 172.17.0.1 2>/dev/null \
        | grep -E '^\{' | tail -1)
  gw=$(printf '%s' "${out}" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("gateway") or "")' 2>/dev/null || true)
  [[ -n "${gw}" ]] || return 1
  printf '%s\n' "${gw}" > "${STATE_DIR}/host_gateway"
  printf '%s\n' "${gw}"
}

log "deploy: bridging the compose stack into the cluster"
GW=$(probe_host_gateway) || die "no in-cluster route to the Docker host; set HOST_GATEWAY=<ip> in .env"
export HOST_GATEWAY="${GW}"
log "deploy: host gateway = ${HOST_GATEWAY} (mlflow:5000, redis:6379, s3:4566)"

envsubst < "${ROOT}/manifests/local/compose-bridge.yaml.tmpl" | "${KCTX[@]}" apply -f - >/dev/null
"${KCTX[@]}" -n model-registry get endpointslice mlflow-bridge -o jsonpath='{.endpoints[0].addresses[0]}' >/dev/null \
  || die "endpoint bridge not applied"

# --- Grafana dashboard (kept as a file so it is reviewable) -----------------
DASHBOARD="${ROOT}/manifests/local/dashboards/churn-canary.json"
if [[ -f "${DASHBOARD}" ]]; then
  "${KCTX[@]}" -n monitoring create configmap grafana-dashboards \
    --from-file=churn-canary.json="${DASHBOARD}" --dry-run=client -o yaml \
    | "${KCTX[@]}" apply -f - >/dev/null
  dash_hash=$(sha256sum "${DASHBOARD}" | cut -d' ' -f1)
  if [[ "$(cat "${STATE_DIR}/dashboard.sha256" 2>/dev/null)" != "${dash_hash}" ]]; then
    printf '%s' "${dash_hash}" > "${STATE_DIR}/dashboard.sha256"
    "${KCTX[@]}" -n monitoring rollout restart deploy/grafana >/dev/null
    "${KCTX[@]}" -n monitoring rollout status deploy/grafana --timeout=120s >/dev/null
  fi
fi

# --- GitOps handover -------------------------------------------------------
log "deploy: applying the ArgoCD Application (serving manifests come from Gitea)"
"${KCTX[@]}" apply -f "${ROOT}/gitops/argocd/application.yaml" >/dev/null
bash "${ROOT}/scripts/argo.sh" sync "$(git -C "${ROOT}" rev-parse HEAD)"

poll 300 3 "InferenceService Ready" bash -c \
  "kubectl --context kind-${KIND_CLUSTER} -n ${APP_NAMESPACE} get inferenceservice churn-predictor -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}' | grep -q True" \
  || { "${KCTX[@]}" -n "${APP_NAMESPACE}" describe inferenceservice churn-predictor | tail -40; die "InferenceService not Ready"; }

poll 180 3 "workloads available" bash -c \
  "kubectl --context kind-${KIND_CLUSTER} -n ${APP_NAMESPACE} get deploy churn-feature-service churn-router churn-shadow -o jsonpath='{range .items[*]}{.status.availableReplicas}{\"\\n\"}{end}' | grep -c '^1$' | grep -q 3" \
  || die "app deployments not available"

ksvc_host=$(kctx -n "${APP_NAMESPACE}" get ksvc churn-predictor-predictor -o jsonpath='{.metadata.name}.{.metadata.namespace}.svc.cluster.local' 2>/dev/null || true)
router_host=$(kctx -n "${APP_NAMESPACE}" get deploy churn-router -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="PRIMARY_HOST")].value}')
log "deploy: KServe cluster-local host = ${ksvc_host:-unknown}"
if [[ -n "${ksvc_host}" && "${ksvc_host}" != "${router_host}" ]]; then
  warn "router PRIMARY_HOST (${router_host}) does not match the ksvc host (${ksvc_host}) - update gitops/apps/churn-inference/app.yaml"
fi

log "deploy: ready (GitOps owns ${APP_NAMESPACE}; ArgoCD revision $(kctx -n argocd get application churn-serving -o jsonpath='{.status.sync.revision}' | cut -c1-8))"
