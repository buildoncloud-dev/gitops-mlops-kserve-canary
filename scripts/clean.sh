#!/usr/bin/env bash
# Remove runtime resources. Three levels:
#   (default)        cluster + compose containers, keep results/ and local images
#   --keep-results   everything temporary: cluster, compose + volumes, built images,
#                    .venv, .cache, .cluster state - but keep results/
#   --all            --keep-results plus results/ (full reset)
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

MODE=cluster
case "${1:-}" in
  --all) MODE=all ;;
  --keep-results) MODE=temp ;;
  "") ;;
  *) die "usage: clean.sh [--keep-results|--all]" ;;
esac

log "clean: deleting kind cluster '${KIND_CLUSTER}' and the local registry"
kind delete cluster --name "${KIND_CLUSTER}" >/dev/null 2>&1 || true
docker rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true

if [[ "${MODE}" == "cluster" ]]; then
  log "clean: stopping the compose stack (volumes kept)"
  ( cd "${ROOT}" && docker compose down >/dev/null 2>&1 ) || true
  log "clean: done (results/ and images kept - use 'make clean-temp' to remove more)"
  exit 0
fi

log "clean: stopping the compose stack and deleting its volumes"
( cd "${ROOT}" && docker compose down -v >/dev/null 2>&1 ) || true

log "clean: removing the tooling venv (${HOME}/.venvs/gitops-mlops-kserve-canary)"
rm -rf "${ROOT}/.venv" "${HOME}/.venvs/gitops-mlops-kserve-canary" 2>/dev/null || true

log "clean: removing caches and local cluster state"
rm -rf "${ROOT}/.cache" "${ROOT}/.cluster" 2>/dev/null || true

log "clean: removing locally built images"
docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null \
  | grep -E '^(localhost:5001/churn/|localhost/mlops-mlflow:)' \
  | while read -r image; do docker rmi -f "${image}" >/dev/null 2>&1 || true; done

if [[ "${MODE}" == "all" ]]; then
  log "clean-all: removing results/"
  rm -rf "${ROOT}/results"
  log "clean-all: done (full reset)"
else
  log "clean-temp: done - results/ kept ($(du -sh "${RESULTS_DIR}" 2>/dev/null | cut -f1))"
fi
