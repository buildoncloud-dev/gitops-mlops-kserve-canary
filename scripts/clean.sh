#!/usr/bin/env bash
# Remove the cluster (+ optionally all local state). results/ survives `clean`
# on purpose: evidence outlives the infrastructure it describes.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ALL=0
[[ "${1:-}" == "--all" ]] && ALL=1

log "clean: deleting kind cluster '${KIND_CLUSTER}' and the local registry"
kind delete cluster --name "${KIND_CLUSTER}" >/dev/null 2>&1 || true
docker rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true

log "clean: stopping the compose stack (volumes kept)"
( cd "${ROOT}" && docker compose down >/dev/null 2>&1 ) || true

if (( ALL == 1 )); then
  log "clean-all: removing results/, .venv, .cache, .cluster and local images"
  rm -rf "${ROOT}/results" "${ROOT}/.venv" "${ROOT}/.cache" "${ROOT}/.cluster"
  docker images --format '{{.Repository}}:{{.Tag}}' | grep -E "^localhost:5001/churn/" | while read -r image; do
    docker rmi -f "${image}" >/dev/null 2>&1 || true
  done
  ( cd "${ROOT}" && docker compose down -v >/dev/null 2>&1 ) || true
  log "clean-all: done (docker compose volumes removed)"
else
  log "clean: done (results/ kept - use 'make clean-all' to remove them too)"
fi
