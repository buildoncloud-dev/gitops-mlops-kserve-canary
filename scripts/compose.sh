#!/usr/bin/env bash
# Bring up the model-registry stack on the Docker host and wait for readiness.
# Idempotent: exits in ~1s when every service is already healthy.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

[[ -f "${ROOT}/.env" ]] || { cp "${ROOT}/.env.example" "${ROOT}/.env"; log "compose: created .env from .env.example"; }
need docker

cd "${ROOT}"

healthy_all() {
  # MLflow readiness covers postgres (its compose dependency) and proves the
  # S3 artifact store is wired up.
  curl -fsS -m 3 "http://127.0.0.1:${MLFLOW_PORT:-5000}/health" >/dev/null 2>&1 || return 1
  docker exec mlops-redis redis-cli ping 2>/dev/null | grep -q PONG || return 1
  docker exec mlops-postgres pg_isready -U mlflow -d mlflow >/dev/null 2>&1 || return 1
  return 0
}

if healthy_all; then
  log "compose: already healthy (no-op)"
  docker compose ps --format '{{.Name}}\t{{.Status}}'
  exit 0
fi

log "compose: starting postgres + s3 (localstack) + redis + mlflow"
docker compose up -d --build

poll 240 2 "mlflow /health" curl -fsS -m 3 "http://127.0.0.1:${MLFLOW_PORT:-5000}/health" \
  || { docker compose logs --tail 40 mlflow | redact; die "mlflow did not become healthy"; }
poll 60 2 "redis PING" bash -c "docker exec mlops-redis redis-cli ping | grep -q PONG" \
  || die "redis did not become healthy"
poll 60 2 "postgres pg_isready" bash -c "docker exec mlops-postgres pg_isready -U mlflow -d mlflow" \
  || die "postgres did not become healthy"

docker compose ps --format '{{.Name}}\t{{.Status}}'
log "compose: ready -> mlflow http://localhost:${MLFLOW_PORT:-5000} | s3 http://localhost:${S3_PORT:-4566} | redis localhost:${REDIS_PORT:-6379}"
