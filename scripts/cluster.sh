#!/usr/bin/env bash
# Cluster bring-up: kind + local registry + Istio + Knative Serving + net-istio
# + cert-manager + KServe + ArgoCD + Gitea + Prometheus/Grafana.
#
# Ordering is deliberate (KServe v0.13 serverless install guide):
#   Istio  ->  Knative Serving + net-istio  ->  KServe   (cert-manager in parallel with Istio)
# Everything is idempotent; `ensure` exits in ~2s when the cluster is healthy.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
source "$(dirname "${BASH_SOURCE[0]}")/lib/manifests.sh"

TIMINGS="${STATE_DIR}/timings.tsv"
touch "${TIMINGS}"

phase() {  # phase <name> <start_epoch>
  local name="$1" start="$2"
  printf '%s\t%s\n' "${name}" "$(( $(date +%s) - start ))" >> "${TIMINGS}"
}

KC=(kubectl --context "kind-${KIND_CLUSTER}")

# ---------------------------------------------------------------- registry ---
start_registry() {
  docker network inspect kind >/dev/null 2>&1 || docker network create kind >/dev/null
  if ! docker inspect "${REGISTRY_NAME}" >/dev/null 2>&1; then
    log "registry: creating ${REGISTRY_NAME} on :${REGISTRY_PORT}"
    docker run -d --restart=always -p "127.0.0.1:${REGISTRY_PORT}:5000" \
      --network kind --name "${REGISTRY_NAME}" "${REGISTRY_IMAGE}" >/dev/null
  else
    docker start "${REGISTRY_NAME}" >/dev/null 2>&1 || true
    docker network connect kind "${REGISTRY_NAME}" >/dev/null 2>&1 || true
  fi
  poll 60 2 "local registry /v2/" curl -fsS "http://127.0.0.1:${REGISTRY_PORT}/v2/" || die "registry not reachable"
}

# ------------------------------------------------------------------- images ---
prepull() {
  local img_list="${STATE_DIR}/public-images.txt"
  public_images > "${img_list}"
  log "prepull: $(wc -l < "${img_list}") public images (parallel, 4 at a time)"
  if ! xargs -a "${img_list}" -P 4 -I{} sh -c 'docker pull -q "{}" >/dev/null 2>&1 || echo "PULL-FAIL {}"' >> "${LOG_DIR}/prepull.log" 2>&1; then
    warn "prepull: some images failed - see results/logs/prepull.log (cluster may still pull them itself)"
  fi
}

load_images() {
  local img_list="${STATE_DIR}/public-images.txt"
  local batch=()
  local loaded=0
  while read -r img; do
    [[ -z "${img}" ]] && continue
    # Skip anything the parallel pull could not fetch (the node pulls it itself).
    docker image inspect "${img}" >/dev/null 2>&1 || continue
    batch+=("${img}")
    if (( ${#batch[@]} >= 6 )); then
      kind load docker-image --name "${KIND_CLUSTER}" "${batch[@]}" >> "${LOG_DIR}/kind-load.log" 2>&1 || warn "kind load failed for: ${batch[*]}"
      loaded=$((loaded + ${#batch[@]}))
      batch=()
    fi
  done < "${img_list}"
  if (( ${#batch[@]} > 0 )); then
    kind load docker-image --name "${KIND_CLUSTER}" "${batch[@]}" >> "${LOG_DIR}/kind-load.log" 2>&1 || warn "kind load failed for: ${batch[*]}"
    loaded=$((loaded + ${#batch[@]}))
  fi
  log "images: ${loaded} loaded into kind (cold-start optimisation)"
}

# ------------------------------------------------------------------ installs ---
install_istio() {
  helm repo add istio https://istio-release.storage.googleapis.com/charts >/dev/null 2>&1 || true
  helm repo update istio >/dev/null 2>&1 || true
  helm upgrade --install istio-base istio/base -n istio-system --create-namespace \
    --version "${ISTIO_VERSION}" --wait --timeout 4m >> "${LOG_DIR}/istio.log" 2>&1
  helm upgrade --install istiod istio/istiod -n istio-system --version "${ISTIO_VERSION}" \
    --wait --timeout 4m \
    --set pilot.resources.requests.cpu=100m \
    --set pilot.resources.requests.memory=256Mi \
    --set pilot.resources.limits.memory=1Gi \
    --set global.proxy.resources.requests.cpu=10m \
    --set global.proxy.resources.requests.memory=32Mi >> "${LOG_DIR}/istio.log" 2>&1
  helm upgrade --install istio-ingressgateway istio/gateway -n istio-system --version "${ISTIO_VERSION}" \
    --wait --timeout 4m \
    --set service.type=ClusterIP \
    --set resources.requests.cpu=50m --set resources.requests.memory=64Mi \
    --set resources.limits.memory=512Mi >> "${LOG_DIR}/istio.log" 2>&1
  "${KC[@]}" apply -f "${ROOT}/manifests/cluster/ingress-nodeport.yaml" >> "${LOG_DIR}/istio.log" 2>&1
  "${KC[@]}" -n istio-system rollout status deploy/istiod --timeout=180s >> "${LOG_DIR}/istio.log" 2>&1
  "${KC[@]}" -n istio-system rollout status deploy/istio-ingressgateway --timeout=180s >> "${LOG_DIR}/istio.log" 2>&1
}

install_cert_manager() {
  "${KC[@]}" apply -f "${MANIFEST_DIR}/cert-manager.yaml" >> "${LOG_DIR}/cert-manager.log" 2>&1
  "${KC[@]}" -n cert-manager rollout status deploy/cert-manager-webhook --timeout=180s >> "${LOG_DIR}/cert-manager.log" 2>&1
  "${KC[@]}" -n cert-manager rollout status deploy/cert-manager-cainjector --timeout=180s >> "${LOG_DIR}/cert-manager.log" 2>&1
  "${KC[@]}" -n cert-manager rollout status deploy/cert-manager --timeout=180s >> "${LOG_DIR}/cert-manager.log" 2>&1
}

install_knative() {
  local crds="${MANIFEST_DIR}/knative-serving-crds.yaml"
  local core="${MANIFEST_DIR}/knative-serving-core.yaml"
  apply_retry "${crds}"
  apply_retry "${core}"
  # The validating webhook must actually be reachable before net-istio is applied,
  # otherwise the apply fails with "connection refused" (seen on a cold cluster).
  poll 180 3 "knative webhook endpoints" bash -c \
    "kubectl --context kind-${KIND_CLUSTER} -n knative-serving get endpoints webhook -o jsonpath='{.subsets[*].addresses[*].ip}' | grep -q ." \
    || warn "knative webhook endpoints not ready"
  apply_retry "${MANIFEST_DIR}/net-istio.yaml"
  "${KC[@]}" -n knative-serving rollout status deploy/controller --timeout=240s >> "${LOG_DIR}/knative.log" 2>&1
  "${KC[@]}" -n knative-serving rollout status deploy/webhook --timeout=240s >> "${LOG_DIR}/knative.log" 2>&1
  "${KC[@]}" -n knative-serving rollout status deploy/activator --timeout=240s >> "${LOG_DIR}/knative.log" 2>&1
  "${KC[@]}" -n knative-serving rollout status deploy/autoscaler --timeout=240s >> "${LOG_DIR}/knative.log" 2>&1
  "${KC[@]}" -n knative-serving rollout status deploy/net-istio-controller --timeout=240s >> "${LOG_DIR}/knative.log" 2>&1
  "${KC[@]}" -n knative-serving rollout status deploy/net-istio-webhook --timeout=240s >> "${LOG_DIR}/knative.log" 2>&1
  "${KC[@]}" -n knative-serving get configmap config-network -o jsonpath='{.data.ingress-class}' >> "${LOG_DIR}/knative.log" 2>&1 || true
}

# kubectl apply with retries: CRD establishment + admission webhooks are racy on
# a fresh kind cluster, and a single failure should not abort the bring-up.
apply_retry() {
  local file="$1" attempt
  for attempt in 1 2 3 4; do
    if "${KC[@]}" apply -f "${file}" >> "${LOG_DIR}/apply.log" 2>&1; then
      return 0
    fi
    warn "apply failed (attempt ${attempt}/4): ${file##*/} - retrying in 10s"
    sleep 10
  done
  tail -20 "${LOG_DIR}/apply.log" >&2
  return 1
}

install_kserve() {
  "${KC[@]}" apply -f "${MANIFEST_DIR}/kserve.yaml" >> "${LOG_DIR}/kserve.log" 2>&1
  "${KC[@]}" -n kserve rollout status deploy/kserve-controller-manager --timeout=300s >> "${LOG_DIR}/kserve.log" 2>&1
  # Serverless (Knative) deployment mode + Istio ingress. Idempotent merge patches.
  "${KC[@]}" -n kserve patch configmap/inferenceservice-config --type merge \
    -p '{"data":{"deploy":"{\"defaultDeploymentMode\":\"Serverless\"}"}}' >> "${LOG_DIR}/kserve.log" 2>&1
  "${KC[@]}" -n kserve patch configmap/inferenceservice-config --type merge \
    -p '{"data":{"ingress":"{\"ingressClassName\":\"istio\",\"ingressDomain\":\"example.com\",\"ingressGateway\":\"knative-serving/knative-ingress-gateway\",\"ingressService\":\"istio-ingressgateway.istio-system.svc.cluster.local\"}"}}' >> "${LOG_DIR}/kserve.log" 2>&1
  poll 120 3 "kserve webhook certificate" bash -c \
    "kubectl --context kind-${KIND_CLUSTER} -n kserve get certificate serving-cert -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}' | grep -q True" \
    || warn "kserve serving-cert not Ready yet"
}

install_argocd() {
  "${KC[@]}" create namespace argocd --dry-run=client -o yaml | "${KC[@]}" apply -f - >> "${LOG_DIR}/argocd.log" 2>&1
  "${KC[@]}" apply -n argocd -f "${MANIFEST_DIR}/argocd.yaml" >> "${LOG_DIR}/argocd.log" 2>&1
  # Fast feedback loop for the demo: reconcile every 10s instead of the 3m default.
  "${KC[@]}" -n argocd patch configmap/argocd-cm --type merge \
    -p '{"data":{"timeout.reconciliation":"10s","timeout.reconciliation.jitter":"0s"}}' >> "${LOG_DIR}/argocd.log" 2>&1
  for d in argocd-application-controller argocd-repo-server argocd-server; do
    "${KC[@]}" -n argocd rollout status "deploy/${d}" --timeout=240s >> "${LOG_DIR}/argocd.log" 2>&1
  done
}

install_gitea() {
  "${KC[@]}" apply -f "${ROOT}/manifests/local/gitea.yaml" >> "${LOG_DIR}/gitea.log" 2>&1
  "${KC[@]}" -n gitea rollout status deploy/gitea --timeout=240s >> "${LOG_DIR}/gitea.log" 2>&1
  poll 120 3 "gitea /api/healthz" bash -c \
    "kubectl --context kind-${KIND_CLUSTER} -n gitea exec deploy/gitea -- curl -fsS http://127.0.0.1:3000/api/healthz" \
    || die "gitea not healthy"
}

install_observability() {
  "${KC[@]}" apply -f "${ROOT}/manifests/local/observability.yaml" >> "${LOG_DIR}/observability.log" 2>&1
  "${KC[@]}" -n monitoring rollout status deploy/prometheus --timeout=180s >> "${LOG_DIR}/observability.log" 2>&1
  "${KC[@]}" -n monitoring rollout status deploy/grafana --timeout=180s >> "${LOG_DIR}/observability.log" 2>&1
}

# -------------------------------------------------------------------- checks ---
istio_ok()      { "${KC[@]}" -n istio-system get deploy istiod >/dev/null 2>&1; }
knative_ok()    { "${KC[@]}" -n knative-serving get deploy controller >/dev/null 2>&1; }
kserve_ok()     { "${KC[@]}" -n kserve get deploy kserve-controller-manager >/dev/null 2>&1; }
argocd_ok()     { "${KC[@]}" -n argocd get deploy argocd-server >/dev/null 2>&1; }
gitea_ok()      { "${KC[@]}" -n gitea get deploy gitea >/dev/null 2>&1; }
observ_ok()     { "${KC[@]}" -n monitoring get deploy grafana >/dev/null 2>&1; }

cluster_ready() {
  cluster_exists && "${KC[@]}" get --raw='/readyz' >/dev/null 2>&1 \
    && istio_ok && knative_ok && kserve_ok && argocd_ok && gitea_ok && observ_ok
}

create_cluster() {
  start_registry
  envsubst < "${ROOT}/manifests/cluster/kind-config.yaml.tmpl" > "${STATE_DIR}/kind-config.yaml"
  if cluster_exists; then
    log "cluster: '${KIND_CLUSTER}' exists"
  else
    log "cluster: creating '${KIND_CLUSTER}' (${KIND_NODE_IMAGE})"
    kind create cluster --config "${STATE_DIR}/kind-config.yaml" --wait 240s >> "${LOG_DIR}/kind-create.log" 2>&1 \
      || { tail -30 "${LOG_DIR}/kind-create.log"; die "kind create failed"; }
  fi
  "${KC[@]}" wait --for=condition=Ready nodes --all --timeout=180s >/dev/null
  # Local registry discovery ConfigMap (kind convention, used by tooling).
  "${KC[@]}" apply -f - <<EOF >> "${LOG_DIR}/kind-create.log" 2>&1
apiVersion: v1
kind: ConfigMap
metadata:
  name: local-registry-hosting
  namespace: kube-public
data:
  localRegistryHosting.v1: |
    host: "localhost:${REGISTRY_PORT}"
    help: "https://kind.sigs.k8s.io/docs/user/local-registry/"
EOF
}

ensure() {
  local t
  if cluster_ready; then
    log "cluster: already healthy (no-op) - istio ${ISTIO_VERSION}, knative ${KNATIVE_VERSION}, kserve ${KSERVE_VERSION}, argocd ${ARGOCD_VERSION}"
    return 0
  fi
  need docker kind kubectl helm envsubst

  t=$(date +%s); fetch_manifests > "${STATE_DIR}/manifests.sha256"; phase "fetch-manifests" "${t}"

  t=$(date +%s); prepull & PREPULL_PID=$!
  create_cluster
  phase "kind-create" "${t}"

  t=$(date +%s); wait "${PREPULL_PID}" || warn "prepull had failures"; phase "prepull-images" "${t}"

  t=$(date +%s); load_images; phase "kind-load-images" "${t}"

  # cert-manager and Istio are independent: install them concurrently.
  t=$(date +%s)
  install_cert_manager & CM_PID=$!
  install_istio        & ISTIO_PID=$!
  wait "${CM_PID}"   || die "cert-manager install failed (results/logs/cert-manager.log)"
  wait "${ISTIO_PID}" || die "istio install failed (results/logs/istio.log)"
  phase "istio+cert-manager" "${t}"

  t=$(date +%s); install_knative || die "knative serving install failed (results/logs/knative.log)"; phase "knative-serving+net-istio" "${t}"
  t=$(date +%s); install_kserve || die "kserve install failed (results/logs/kserve.log)"; phase "kserve" "${t}"

  t=$(date +%s)
  install_argocd & ARGO_PID=$!
  install_gitea & GITEA_PID=$!
  install_observability & OBS_PID=$!
  wait "${ARGO_PID}" || die "argocd install failed (results/logs/argocd.log)"
  wait "${GITEA_PID}" || die "gitea install failed (results/logs/gitea.log)"
  wait "${OBS_PID}"  || die "observability install failed (results/logs/observability.log)"
  phase "argocd+gitea+observability" "${t}"

  cluster_ready || die "cluster did not reach the expected state"
  log "cluster: ready"
  column -t -s $'\t' "${TIMINGS}" 2>/dev/null || cat "${TIMINGS}"
}

delete_cluster() {
  kind delete cluster --name "${KIND_CLUSTER}" >/dev/null 2>&1 || true
  docker rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
  rm -f "${STATE_DIR}/kind-config.yaml"
  log "cluster: deleted"
}

case "${1:-ensure}" in
  ensure)   ensure ;;
  create)   create_cluster ;;
  delete)   delete_cluster ;;
  prepull)  prepull ;;
  *)        die "usage: cluster.sh [ensure|create|delete|prepull]" ;;
esac
