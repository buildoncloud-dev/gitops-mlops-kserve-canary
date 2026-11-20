#!/usr/bin/env bash
# Reset per-run state without recreating the cluster (<30s):
#   - restart router + shadow (clears the agreement window, JSONL log, counters)
#   - restart Prometheus (counters start from zero, so query results are per-run)
#   - restore the "stable at 100%" starting point in Git
# Cluster, images, model registry and Feast data are untouched.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

K=(kubectl --context "kind-${KIND_CLUSTER}")
started=$(date +%s)

log "fast-reset: restarting router/shadow/prometheus"
"${K[@]}" -n "${APP_NAMESPACE}" rollout restart deploy/churn-router >/dev/null
"${K[@]}" -n "${APP_NAMESPACE}" rollout restart deploy/churn-shadow >/dev/null
"${K[@]}" -n monitoring rollout restart deploy/prometheus >/dev/null 2>/dev/null || true

"${K[@]}" -n "${APP_NAMESPACE}" rollout status deploy/churn-router --timeout=90s >/dev/null
"${K[@]}" -n "${APP_NAMESPACE}" rollout status deploy/churn-shadow --timeout=90s >/dev/null
"${K[@]}" -n monitoring rollout status deploy/prometheus --timeout=90s >/dev/null 2>/dev/null || true

log "fast-reset: restoring the stable baseline in Git (model $(bash "${ROOT}/scripts/lib/alias.sh" stable), 0% canary)"
bash "${ROOT}/scripts/lib/baseline.sh" >/dev/null

log "fast-reset: done in $(( $(date +%s) - started ))s"
