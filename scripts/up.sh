#!/usr/bin/env bash
# `make up`: idempotent full bring-up with per-phase timing.
#   compose -> venv -> (cluster || seed) -> images -> deploy
# Re-running on a healthy stack exits in a couple of seconds.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

TIMINGS="${STATE_DIR}/timings.tsv"
# Fresh per run: the timing table describes this bring-up, not the history of all runs.
: > "${TIMINGS}"
record() { printf '%s\t%s\n' "$1" "$2" >> "${TIMINGS}"; }

stack_healthy() {
  curl -fsS -m 3 "${MLFLOW_TRACKING_URI}/health" >/dev/null 2>&1 || return 1
  docker exec mlops-redis redis-cli ping 2>/dev/null | grep -q PONG || return 1
  kubectl --context "kind-${KIND_CLUSTER}" get --raw='/readyz' >/dev/null 2>&1 || return 1
  kubectl --context "kind-${KIND_CLUSTER}" -n "${APP_NAMESPACE}" get inferenceservice churn-predictor \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True || return 1
  [[ "$(kubectl --context "kind-${KIND_CLUSTER}" -n argocd get application churn-serving \
        -o jsonpath='{.status.health.status}' 2>/dev/null)" == "Healthy" ]] || return 1
}

fingerprint() {
  ( cd "${ROOT}" && find src manifests gitops versions.env -type f -print0 \
      | sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1 )
}

WANT_FP=$(fingerprint)
if stack_healthy && [[ -f "${STATE_DIR}/up.stamp" ]] && [[ "$(cat "${STATE_DIR}/up.stamp")" == "${WANT_FP}" ]]; then
  log "up: stack already healthy and unchanged (no-op)"
  column -t -s $'\t' "${TIMINGS}" | tail -12 || true
  exit 0
fi

if [[ "${1:-}" == "--noop-check" ]]; then
  stack_healthy || die "stack not healthy"
  log "up: no-op check passed (stack healthy)"
  exit 0
fi

T0=$(date +%s)

t=$(date +%s); bash "${ROOT}/scripts/compose.sh" 2>&1 | tail -6; record "compose" "$(( $(date +%s) - t ))"

t=$(date +%s); bash "${ROOT}/scripts/venv.sh"; record "venv" "$(( $(date +%s) - t ))"

# Cluster bring-up and dataset/model seeding are independent: run them together.
t=$(date +%s)
bash "${ROOT}/scripts/cluster.sh" ensure > "${LOG_DIR}/cluster-up.log" 2>&1 &
CLUSTER_PID=$!
bash "${ROOT}/scripts/seed.sh" 2>&1 | tail -14
SEED_RC=${PIPESTATUS[0]}
wait "${CLUSTER_PID}" || { tail -40 "${LOG_DIR}/cluster-up.log"; die "cluster bring-up failed"; }
record "cluster+seed" "$(( $(date +%s) - t ))"
[[ ${SEED_RC} -eq 0 ]] || die "seeding failed"

t=$(date +%s); bash "${ROOT}/scripts/images.sh" 2>&1 | tail -6; record "images" "$(( $(date +%s) - t ))"

t=$(date +%s); bash "${ROOT}/scripts/gitops-bootstrap.sh" 2>&1 | tail -3; record "gitops-bootstrap" "$(( $(date +%s) - t ))"
t=$(date +%s); bash "${ROOT}/scripts/deploy.sh" 2>&1 | tail -8; record "deploy" "$(( $(date +%s) - t ))"

printf '%s' "${WANT_FP}" > "${STATE_DIR}/up.stamp"
TOTAL=$(( $(date +%s) - T0 ))

# Persist the timing table for the report (results/ is the evidence dir).
"$(venv_py)" - "${TOTAL}" <<'PY'
import json, pathlib, sys
total = int(sys.argv[1])
rows = []
for line in pathlib.Path(".cluster/timings.tsv").read_text().splitlines():
    if not line.strip():
        continue
    name, seconds = line.split("\t")
    rows.append({"phase": name, "seconds": int(seconds)})
budgets = {"compose": 120, "venv": 90, "cluster+seed": 600, "images": 240,
           "gitops-bootstrap": 60, "deploy": 240, "fetch-manifests": 30,
           "kind-create": 240, "prepull-images": 240, "kind-load-images": 180,
           "istio+cert-manager": 240, "knative-serving+net-istio": 240, "kserve": 240,
           "argocd+gitea+observability": 240}
for row in rows:
    row["budget_seconds"] = budgets.get(row["phase"])
    row["over_budget"] = bool(row["budget_seconds"] and row["seconds"] > row["budget_seconds"])
out = pathlib.Path("results/raw/up-timing.json")
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(json.dumps({"total_seconds": total, "phases": rows}, indent=2))
print(f"\n{'phase':32} {'seconds':>8} {'budget':>8}  flag")
print("-" * 62)
for row in rows:
    flag = "OVER" if row["over_budget"] else ""
    print(f"{row['phase']:32} {row['seconds']:>8} {str(row['budget_seconds'] or '-'):>8}  {flag}")
print(f"{'TOTAL':32} {total:>8}")
PY

log "up: ready in ${TOTAL}s"
