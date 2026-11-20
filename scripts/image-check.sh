#!/usr/bin/env bash
# Verify every pinned image reference actually exists (fail-fast, ~20s).
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

IMAGES=(
  "${KIND_NODE_IMAGE}" "${PYTHON_IMAGE}" "${REGISTRY_IMAGE}"
  "${MLFLOW_IMAGE}" "${POSTGRES_IMAGE}" "${MINIO_IMAGE}" "${REDIS_IMAGE}"
  "${GITEA_IMAGE}" "${PROMETHEUS_IMAGE}" "${GRAFANA_IMAGE}"
  "docker.io/istio/pilot:${ISTIO_VERSION}"
  "docker.io/istio/proxyv2:${ISTIO_VERSION}"
  "quay.io/jetstack/cert-manager-controller:v${CERT_MANAGER_VERSION}"
  "ghcr.io/kserve/kserve-controller:v${KSERVE_VERSION}"
  "quay.io/argoproj/argocd:v${ARGOCD_VERSION}"
  "gcr.io/knative-releases/knative.dev/serving/cmd/controller:knative-v${KNATIVE_VERSION}"
)
[[ "${1:-}" == "--with-mc" ]] && IMAGES+=("${MINIO_MC_IMAGE}")

fail=0
for img in "${IMAGES[@]}"; do
  if docker manifest inspect "${img}" >/dev/null 2>&1; then
    printf 'OK    %s\n' "${img}"
  else
    printf 'FAIL  %s\n' "${img}"
    fail=$((fail + 1))
  fi
done
(( fail == 0 )) || { warn "${fail} pinned image(s) not pullable"; exit 1; }
log "image-check: all ${#IMAGES[@]} pinned images exist"
