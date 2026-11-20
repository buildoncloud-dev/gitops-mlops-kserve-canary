#!/usr/bin/env bash
# Build the three application images and push them to the local kind registry.
# Docker layer caching makes a no-change rebuild a few seconds; correctness beats
# a clever cache key here, because the feature-service image bakes Feast's registry.db.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

need docker curl
REGISTRY="localhost:${REGISTRY_PORT}"

poll 60 2 "local registry" curl -fsS "http://127.0.0.1:${REGISTRY_PORT}/v2/" || die "registry not reachable - run 'make cluster'"

build_and_push() {
  local image="$1" dir="$2"
  local ref="${REGISTRY}/churn/${image}:${APP_VERSION}"
  log "images: building ${ref}"
  DOCKER_BUILDKIT=1 docker build \
    --build-arg "PYTHON_IMAGE=${PYTHON_IMAGE}" \
    -f "${ROOT}/src/${dir}/Dockerfile" \
    -t "${ref}" "${ROOT}" >> "${LOG_DIR}/images.log" 2>&1 \
    || { tail -25 "${LOG_DIR}/images.log"; die "docker build failed for ${image}"; }
  docker push "${ref}" >> "${LOG_DIR}/images.log" 2>&1 || die "docker push failed for ${image}"
  local digest
  digest=$(docker image inspect --format '{{index .RepoDigests 0}}' "${ref}" 2>/dev/null || true)
  log "images: pushed ${ref} ${digest:+(${digest##*@})}"
}

started=$(date +%s)
build_and_push churn-predictor predictor
build_and_push churn-feature-service feature_service
build_and_push churn-router router
log "images: 3 images ready in $(( $(date +%s) - started ))s"
docker images --format '{{.Repository}}:{{.Tag}}  {{.Size}}' | grep 'localhost:5001/churn' || true
