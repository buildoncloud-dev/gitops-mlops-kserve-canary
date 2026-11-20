#!/usr/bin/env bash
# Fetch the exact upstream manifests we install and derive the image list for
# pre-pulling. Downloaded files are hash-recorded so results/ can prove what ran.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

MANIFEST_DIR="${ROOT}/.cache/manifests"
mkdir -p "${MANIFEST_DIR}"

declare -A MANIFEST_URLS=(
  [knative-serving-crds]="https://github.com/knative/serving/releases/download/knative-v${KNATIVE_VERSION}/serving-crds.yaml"
  [knative-serving-core]="https://github.com/knative/serving/releases/download/knative-v${KNATIVE_VERSION}/serving-core.yaml"
  [net-istio]="https://github.com/knative/net-istio/releases/download/knative-v${KNATIVE_VERSION}/release.yaml"
  [cert-manager]="https://github.com/cert-manager/cert-manager/releases/download/v${CERT_MANAGER_VERSION}/cert-manager.yaml"
  [kserve]="https://github.com/kserve/kserve/releases/download/v${KSERVE_VERSION}/kserve.yaml"
  [argocd]="https://raw.githubusercontent.com/argoproj/argo-cd/v${ARGOCD_VERSION}/manifests/install.yaml"
)

fetch_manifests() {
  local args=() name url
  for name in "${!MANIFEST_URLS[@]}"; do
    url="${MANIFEST_URLS[$name]}"
    args+=("${name}=${url}")
  done
  # Parallel, retrying downloads (curl hung for minutes on this network).
  python3 "${ROOT}/scripts/lib/fetch.py" --out "${MANIFEST_DIR}" "${args[@]}"
}

# Public images referenced by the pinned manifests (excludes registry:2 / our own).
public_images() {
  local f
  {
    for f in "${MANIFEST_DIR}"/*.yaml; do
      [[ -f "${f}" ]] || continue
      grep -hoE '^\s*image:\s*"?[^"[:space:]]+"?' "${f}" | sed -E 's/^\s*image:\s*"?//; s/"$//'
    done
    printf '%s\n' "${KIND_NODE_IMAGE}" "${PYTHON_IMAGE}" "${MLFLOW_IMAGE}" \
      "${POSTGRES_IMAGE}" "${MINIO_IMAGE}" "${MINIO_MC_IMAGE}" "${REDIS_IMAGE}" \
      "${REGISTRY_IMAGE}" "${PROMETHEUS_IMAGE}" "${GRAFANA_IMAGE}" "${GITEA_IMAGE}"
  } | grep -vE '^(localhost|127\.0\.0\.1)' | sort -u
}
