#!/usr/bin/env bash
# One-screen state dump used by the demo and by the README screenshots.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

K=(kubectl --context "kind-${KIND_CLUSTER}")

echo "== compose =="
docker compose -f "${ROOT}/docker-compose.yml" ps --format '{{.Name}}\t{{.Status}}' 2>/dev/null || echo "not running"

echo
echo "== cluster =="
if cluster_exists; then
  "${K[@]}" get nodes -o wide --no-headers | awk '{print $1, $2, $6}'
  echo "istio: $("${K[@]}" -n istio-system get deploy istiod -o jsonpath='{.status.readyReplicas}/{.status.replicas}' 2>/dev/null) ready | knative: $("${K[@]}" -n knative-serving get deploy controller -o jsonpath='{.status.readyReplicas}/{.status.replicas}' 2>/dev/null) ready | kserve: $("${K[@]}" -n kserve get deploy kserve-controller-manager -o jsonpath='{.status.readyReplicas}/{.status.replicas}' 2>/dev/null) ready"
else
  echo "no kind cluster '${KIND_CLUSTER}'"
fi

echo
echo "== serving =="
"${K[@]}" -n "${APP_NAMESPACE}" get inferenceservice churn-predictor \
  -o custom-columns='NAME:.metadata.name,READY:.status.conditions[?(@.type=="Ready")].status,URL:.status.url,VERSION:.spec.predictor.containers[0].env[?(@.name=="MODEL_VERSION")].value,CANARY:.spec.predictor.canaryTrafficPercent' 2>/dev/null || true
"${K[@]}" -n "${APP_NAMESPACE}" get pods -l 'app in (churn-router,churn-feature-service,churn-shadow)' 2>/dev/null || true
"${K[@]}" -n "${APP_NAMESPACE}" get ksvc 2>/dev/null || true

echo
echo "== gitops =="
bash "${ROOT}/scripts/argo.sh" status 2>/dev/null || echo "argocd not ready"
echo "git: $(git -C "${ROOT}" rev-parse --short HEAD 2>/dev/null) $(git -C "${ROOT}" log -1 --pretty=%s 2>/dev/null)"
echo "gitea: http://localhost:${GITEA_NODE_PORT}/mlops/gitops-mlops-kserve-canary"

echo
echo "== registry =="
curl -fsS -m 5 "${MLFLOW_TRACKING_URI}/api/2.0/mlflow/registered-models/get?name=${MODEL_NAME}" 2>/dev/null \
  | jq -r '.registered_model.latest_versions[]? | "version \(.version)  status \(.status)  run \(.run_id[0:8])"' 2>/dev/null || echo "mlflow not reachable"
for alias in Production Staging Previous; do
  v=$(curl -fsS -m 5 "${MLFLOW_TRACKING_URI}/api/2.0/mlflow/registered-models/alias?name=${MODEL_NAME}&alias=${alias}" 2>/dev/null | jq -r '.model_version.version // empty')
  [[ -n "${v}" ]] && echo "alias ${alias} -> version ${v}"
done

echo
echo "== endpoints =="
echo "mlflow    ${MLFLOW_TRACKING_URI}"
echo "grafana   http://localhost:${GRAFANA_NODE_PORT}"
echo "ingress   http://localhost:${INGRESS_NODE_PORT} (Host: churn-predictor.${APP_NAMESPACE}.${KSERVE_DOMAIN:-example.com})"
echo "router    kubectl -n ${APP_NAMESPACE} port-forward svc/churn-router 8081:8080"
