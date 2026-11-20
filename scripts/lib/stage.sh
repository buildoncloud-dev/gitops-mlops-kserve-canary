#!/usr/bin/env bash
# One canary stage: promote through Git, generate traffic, assert the split.
# Used by scripts/canary-rollout.sh and by the scenario suite (single-stage runs).
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

PCT="${1:?usage: stage.sh <0|10|50|100> [requests]}"
REQUESTS="${2:-${REQUESTS:-300}}"
TOLERANCE="${TOLERANCE:-6}"
PY=$(venv_py)

STABLE=$(bash "${ROOT}/scripts/lib/alias.sh" get Production)
CHALLENGER=$(bash "${ROOT}/scripts/lib/alias.sh" get Staging)
[[ -n "${CHALLENGER}" ]] || die "no Staging alias (run 'make seed')"

STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
T0=$(date +%s)
log "canary: ---- ${PCT}% (stable v${STABLE}, challenger v${CHALLENGER}) ----"
bash "${ROOT}/scripts/promote.sh" --percent "${PCT}" --version "${CHALLENGER}" --quiet

csv="${METRICS_DIR}/traffic-canary-${PCT}.csv"
json="${RAW_DIR}/traffic-canary-${PCT}.json"
"${PY}" "${ROOT}/src/loadgen/loadgen.py" \
  --url "http://localhost:${INGRESS_NODE_PORT}" \
  --host "churn-predictor.${APP_NAMESPACE}.${KSERVE_DOMAIN:-example.com}" \
  --requests "${REQUESTS}" --concurrency 8 --customers 400 \
  --out "${csv}" --json-out "${json}" --label "canary-${PCT}" \
  > "${LOG_DIR}/traffic-canary-${PCT}.log" 2>&1 \
  || warn "loadgen reported non-zero (see results/logs/traffic-canary-${PCT}.log)"

if (( PCT == 100 )); then
  expectations=(--expect "${CHALLENGER}:100")
  expected_text="100% v${CHALLENGER}"
else
  expectations=(--expect "${CHALLENGER}:${PCT}" --expect "${STABLE}:$((100 - PCT))")
  expected_text="${PCT}% v${CHALLENGER} / $((100 - PCT))% v${STABLE} (+/-${TOLERANCE}pp)"
fi

if "${PY}" "${ROOT}/src/loadgen/verify_split.py" "${csv}" "${expectations[@]}" \
     --tolerance "${TOLERANCE}" --min-samples 100 > "${RAW_DIR}/split-canary-${PCT}.json" 2>&1; then
  status=PASS; rc=0
else
  status=FAIL; rc=1
fi
actual=$("${PY}" -c "import json;d=json.load(open('${RAW_DIR}/split-canary-${PCT}.json'));print(' '.join(f\"v{c['version']}={c['actual_pct']}%\" for c in d['expectations']))")

"${PY}" "${ROOT}/scripts/lib/record.py" \
  --name "canary-${PCT}" --expected "${expected_text}" \
  --actual "${actual} over ${REQUESTS} requests" \
  --status "${status}" --duration "$(( $(date +%s) - T0 ))" --started "${STARTED}" \
  --log "${LOG_DIR}/traffic-canary-${PCT}.log" \
  --details "$(jq -nc --argjson pct "${PCT}" --arg stable "${STABLE}" --arg challenger "${CHALLENGER}" \
      --slurpfile traffic "${json}" --slurpfile split "${RAW_DIR}/split-canary-${PCT}.json" \
      '{stage_percent:$pct, stable_version:$stable, challenger_version:$challenger, traffic:$traffic[0], split:$split[0]}')"
exit "${rc}"
