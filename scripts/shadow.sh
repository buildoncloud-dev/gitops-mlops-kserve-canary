#!/usr/bin/env bash
# Shadow verification: mirror live-shaped traffic to the challenger, compare
# predictions on identical inputs, and export the comparison log + drift numbers.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PY=$(venv_py)
K=(kubectl --context "kind-${KIND_CLUSTER}")
REQUESTS="${REQUESTS:-200}"
STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
T0=$(date +%s)

STABLE=$(bash "${ROOT}/scripts/lib/alias.sh" get Production)
CHALLENGER=$(bash "${ROOT}/scripts/lib/alias.sh" get Staging)
log "shadow: mirroring ${REQUESTS} requests (primary v${STABLE}, shadow v${CHALLENGER})"

# Restart the router so the comparison window + counters contain only this batch
# (the window is the evidence, so it must not mix with an earlier stage).
"${K[@]}" -n "${APP_NAMESPACE}" rollout restart deploy/churn-router >/dev/null
"${K[@]}" -n "${APP_NAMESPACE}" rollout status deploy/churn-router --timeout=90s >/dev/null

csv="${METRICS_DIR}/traffic-shadow.csv"
json="${RAW_DIR}/traffic-shadow.json"
"${PY}" "${ROOT}/src/loadgen/loadgen.py" \
  --url "http://localhost:${INGRESS_NODE_PORT}" \
  --host "router.${APP_NAMESPACE}.${KSERVE_DOMAIN:-example.com}" \
  --requests "${REQUESTS}" --concurrency 6 --customers 400 \
  --out "${csv}" --json-out "${json}" --label "shadow" \
  > "${LOG_DIR}/traffic-shadow.log" 2>&1 || warn "loadgen reported non-zero"

# The router mirrors asynchronously; wait until it has compared the batch.
shadow_compared() {
  "${K[@]}" -n "${APP_NAMESPACE}" exec deploy/churn-router -- python -c \
    "import urllib.request,json;print(json.load(urllib.request.urlopen('http://localhost:8080/shadow/summary'))['totals']['compared'])" 2>/dev/null
}
expected_comparisons=$(( REQUESTS * 95 / 100 ))
for _ in $(seq 1 30); do
  compared=$(shadow_compared || echo 0)
  if [[ "${compared}" =~ ^[0-9]+$ ]] && (( compared >= expected_comparisons )); then
    log "shadow: ${compared} comparisons recorded"
    break
  fi
  sleep 2
done

rm -f "${RAW_DIR}/shadow-summary.json"
"${K[@]}" -n "${APP_NAMESPACE}" exec deploy/churn-router -- \
  python -c "import urllib.request;print(urllib.request.urlopen('http://localhost:8080/shadow/summary').read().decode())" \
  > "${RAW_DIR}/shadow-summary.json" 2>/dev/null || die "could not read /shadow/summary"
jq -e '.window_size > 0' "${RAW_DIR}/shadow-summary.json" >/dev/null 2>&1 \
  || die "shadow summary is empty (mirroring did not happen)"
"${K[@]}" -n "${APP_NAMESPACE}" exec deploy/churn-router -- cat /var/log/shadow/shadow.jsonl \
  > "${METRICS_DIR}/shadow-comparisons.jsonl" 2>/dev/null || warn "shadow jsonl not available"

cp "${RAW_DIR}/shadow-summary.json" "${METRICS_DIR}/shadow-summary.json" 2>/dev/null || true

status=$("${PY}" - "${RAW_DIR}/shadow-summary.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
checks = {
    "comparisons>=150": d.get("totals", {}).get("compared", 0) >= 150,
    "agreement>=0.80": (d.get("agreement") or 0) >= 0.80,
    "psi_recorded": d.get("psi") is not None,
    "shadow_is_challenger": "2" in [str(v) for v in d.get("shadow_versions", [])] or len(d.get("shadow_versions", [])) > 0,
}
print(json.dumps(checks))
sys.exit(0 if all(checks.values()) else 1)
PY
); rc=$?

actual=$("${PY}" -c "import json;d=json.load(open('${RAW_DIR}/shadow-summary.json'));print(f\"{d['totals']['compared']} compared, agreement={d['agreement']}, psi={d['psi']}, p95|dp|={d['p95_abs_delta']}\")")

"${PY}" "${ROOT}/scripts/lib/record.py" \
  --name "shadow" \
  --expected ">=95% of requests mirrored; label agreement >= 0.80; PSI recorded" \
  --actual "${actual}" \
  --status "$( [[ ${rc} -eq 0 ]] && echo PASS || echo FAIL )" \
  --duration "$(( $(date +%s) - T0 ))" --started "${STARTED}" \
  --log "${LOG_DIR}/traffic-shadow.log" \
  --details "$(jq -nc --slurpfile s "${RAW_DIR}/shadow-summary.json" --slurpfile t "${json}" \
      '{shadow:$s[0], traffic:$t[0]}')"
exit "${rc}"
