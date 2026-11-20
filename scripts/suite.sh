#!/usr/bin/env bash
# Scenario suite: every check asserts, writes results/raw/<scenario>.json and a
# timestamped log, then regenerates the report. `make test` exits non-zero on
# failure *after* the evidence is on disk; `make demo` narrates and continues.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

MODE=test
ONLY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode) MODE="$2"; shift 2 ;;
    --scenario) ONLY="$2"; shift 2 ;;
    *) die "unknown argument: $1" ;;
  esac
done

PY=$(venv_py)
K=(kubectl --context "kind-${KIND_CLUSTER}")
FAILURES=0
RUN_TAG=$(date -u +%Y%m%dT%H%M%SZ)
SUITE_START=$(date +%s)
LOG="${LOG_DIR}/suite-${RUN_TAG}.log"
exec > >(tee -a "${LOG}") 2>&1

log "suite: mode=${MODE} only=${ONLY:-all} tag=${RUN_TAG}"

prom_query() {  # prom_query <expr> -> raw JSON from the Prometheus API
  # The query is base64-encoded so PromQL quotes/braces survive every shell layer.
  local encoded tmp
  encoded=$(printf '%s' "$1" | base64 -w0)
  tmp=$(mktemp)
  "${K[@]}" -n "${APP_NAMESPACE}" exec deploy/churn-router -- python -c "
import base64, urllib.parse, urllib.request
q = base64.b64decode('${encoded}').decode()
print(urllib.request.urlopen('http://prometheus.monitoring.svc.cluster.local:9090/api/v1/query?query=' + urllib.parse.quote(q), timeout=10).read().decode())
" > "$tmp" 2>>"${LOG_DIR}/prom-query.err"
  cat "$tmp"
  rm -f "$tmp"
}

# Query with retries: a pod rollout can make one exec fail; the evidence should not lie.
pq() {
  local out="" attempt
  for attempt in 1 2 3; do
    out=$(prom_query "$1")
    [[ -n "${out}" ]] && { printf '%s' "${out}"; return 0; }
    sleep 2
  done
  printf '{}'
}

should_run() { [[ -z "${ONLY}" || "${ONLY}" == "$1" ]]; }

record() {  # record <name> <expected> <actual> <status> <started> <duration> <details-json> <log>
  "${PY}" "${ROOT}/scripts/lib/record.py" --name "$1" --expected "$2" --actual "$3" \
    --status "$4" --started "$5" --duration "$6" --details "$7" --log "$8" >/dev/null
  [[ "$4" == "PASS" ]] || FAILURES=$((FAILURES + 1))
}

# ---------------------------------------------------------------- scenarios ---
scenario_baseline() {
  local started t0
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  bash "${ROOT}/scripts/lib/baseline.sh" > "${LOG_DIR}/baseline-${RUN_TAG}.log" 2>&1 || {
    record baseline "stable model at 0% canary" "baseline restore failed" FAIL "${started}" "$(( $(date +%s) - t0 ))" '{}' "${LOG_DIR}/baseline-${RUN_TAG}.log"
    return 1
  }
  local version percent
  version=$("${PY}" "${ROOT}/scripts/lib/promotion.py" show --manifest "${ROOT}/gitops/apps/churn-inference/inferenceservice.yaml" | jq -r .model_version)
  percent=$("${PY}" "${ROOT}/scripts/lib/promotion.py" show --manifest "${ROOT}/gitops/apps/churn-inference/inferenceservice.yaml" | jq -r .canary_percent)
  if [[ "${percent}" == "100" ]]; then
    record baseline "InferenceService pinned to the stable version, no canary split" \
      "MODEL_VERSION=${version}, canaryTrafficPercent=${percent}" PASS "${started}" "$(( $(date +%s) - t0 ))" \
      "$(jq -nc --arg v "${version}" --argjson p "${percent}" '{model_version:$v,canary_percent:$p}')" "${LOG_DIR}/baseline-${RUN_TAG}.log"
  else
    record baseline "InferenceService pinned to the stable version, no canary split" \
      "canaryTrafficPercent=${percent}" FAIL "${started}" "$(( $(date +%s) - t0 ))" '{}' "${LOG_DIR}/baseline-${RUN_TAG}.log"
    return 1
  fi
}

scenario_registry_aliases() {
  local started t0 production staging versions
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  production=$(bash "${ROOT}/scripts/lib/alias.sh" get Production)
  staging=$(bash "${ROOT}/scripts/lib/alias.sh" get Staging)
  versions=$(bash "${ROOT}/scripts/lib/alias.sh" versions | tr '\n' ',' | sed 's/,$//')
  local status=PASS
  [[ -n "${production}" && -n "${staging}" && "${production}" != "${staging}" ]] || status=FAIL
  record registry-aliases "MLflow model with Production and Staging aliases on distinct versions" \
    "versions=[${versions}] Production=v${production:-none} Staging=v${staging:-none}" "${status}" \
    "${started}" "$(( $(date +%s) - t0 ))" \
    "$(jq -nc --arg p "${production}" --arg s "${staging}" --arg v "${versions}" '{production:$p,staging:$s,versions:$v}')" \
    "${LOG_DIR}/registry-aliases-${RUN_TAG}.log"
  [[ "${status}" == "PASS" ]]
}

scenario_feast_online() {
  local started t0
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  if "${PY}" "${ROOT}/scripts/lib/feature_check.py" --repo "${ROOT}/src/feature_repo" \
       --parquet "${ROOT}/src/feature_repo/data/churn_features.parquet" \
       --out "${RAW_DIR}/feast.json" --csv "${METRICS_DIR}/feature-latency.csv" \
       > "${LOG_DIR}/feast-online-${RUN_TAG}.log" 2>&1; then
    local summary
    summary=$(jq -c '{checked: .checked_entities, mismatches: .mismatches, p95_ms: .lookup_ms.p95}' "${RAW_DIR}/feast.json")
    record feast-online "50 entities: online (Redis) == offline (parquet)" \
      "${summary}" PASS "${started}" "$(( $(date +%s) - t0 ))" "$(cat "${RAW_DIR}/feast.json")" \
      "${LOG_DIR}/feast-online-${RUN_TAG}.log"
  else
    record feast-online "50 entities: online (Redis) == offline (parquet)" \
      "$(jq -c '{mismatches: .mismatches}' "${RAW_DIR}/feast.json" 2>/dev/null || echo 'check failed')" FAIL \
      "${started}" "$(( $(date +%s) - t0 ))" '{}' "${LOG_DIR}/feast-online-${RUN_TAG}.log"
    return 1
  fi
}

scenario_serving_ready() {
  local started t0 ready url model_version minscale code payload
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  ready=$("${K[@]}" -n "${APP_NAMESPACE}" get inferenceservice churn-predictor \
    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
  url=$("${K[@]}" -n "${APP_NAMESPACE}" get inferenceservice churn-predictor -o jsonpath='{.status.url}' 2>/dev/null)
  minscale=$("${K[@]}" -n "${APP_NAMESPACE}" get ksvc churn-predictor-predictor \
    -o jsonpath='{.spec.template.metadata.annotations.autoscaling\.knative\.dev/min-scale}' 2>/dev/null)
  model_version=$("${K[@]}" -n "${APP_NAMESPACE}" get inferenceservice churn-predictor \
    -o jsonpath='{.spec.predictor.containers[0].env[?(@.name=="MODEL_VERSION")].value}' 2>/dev/null)

  code=$(curl -s -o /tmp/pred-${RUN_TAG}.json -w '%{http_code}' -m 20 \
    -H "Host: router.${APP_NAMESPACE}.${KSERVE_DOMAIN:-example.com}" \
    -H 'Content-Type: application/json' \
    -d '{"customer_id":"C000123"}' \
    "http://localhost:${INGRESS_NODE_PORT}/predict" || echo 000)
  payload=$(head -c 200 /tmp/pred-${RUN_TAG}.json 2>/dev/null || true)

  local status=PASS
  [[ "${ready}" == "True" && "${code}" == "200" && "${minscale}" == "1" ]] || status=FAIL
  record serving-ready "InferenceService Ready, minScale=1, 1 prediction for C000123" \
    "ready=${ready} url=${url} minScale=${minscale} model=v${model_version} http=${code} body=$(printf '%s' "${payload}" | tr -d '\n' | cut -c1-120)" \
    "${status}" "${started}" "$(( $(date +%s) - t0 ))" \
    "$(jq -nc --arg ready "${ready}" --arg url "${url}" --arg ms "${minscale}" --arg v "${model_version}" --arg code "${code}" \
        '{ready:$ready,url:$url,min_scale:$ms,model_version:$v,http_code:$code}')" \
    "${LOG_DIR}/serving-ready-${RUN_TAG}.log"
  [[ "${status}" == "PASS" ]]
}

scenario_shadow() {
  bash "${ROOT}/scripts/shadow.sh" >> "${LOG_DIR}/shadow-${RUN_TAG}.log" 2>&1
}

scenario_rollback() {
  local started t0 stable csv json
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  bash "${ROOT}/scripts/promote.sh" --rollback >> "${LOG_DIR}/rollback-${RUN_TAG}.log" 2>&1 || {
    record rollback "git revert back to the previous model version at 100%" "promotion failed" FAIL \
      "${started}" "$(( $(date +%s) - t0 ))" '{}' "${LOG_DIR}/rollback-${RUN_TAG}.log"; return 1; }

  stable=$(bash "${ROOT}/scripts/lib/alias.sh" get Production)
  csv="${METRICS_DIR}/traffic-rollback.csv"; json="${RAW_DIR}/traffic-rollback.json"
  "${PY}" "${ROOT}/src/loadgen/loadgen.py" --url "http://localhost:${INGRESS_NODE_PORT}" \
    --host "router.${APP_NAMESPACE}.${KSERVE_DOMAIN:-example.com}" \
    --requests 200 --concurrency 8 --out "${csv}" --json-out "${json}" --label rollback \
    >> "${LOG_DIR}/rollback-${RUN_TAG}.log" 2>&1 || true

  local status=PASS actual
  if "${PY}" "${ROOT}/src/loadgen/verify_split.py" "${csv}" --expect "${stable}:100" --tolerance 0.5 \
       > "${RAW_DIR}/split-rollback.json" 2>&1; then status=PASS; else status=FAIL; fi
  actual=$(jq -c '{expectations: [.expectations[] | {version, actual_pct}], pass}' "${RAW_DIR}/split-rollback.json" 2>/dev/null || echo '{}')
  record rollback "all traffic back on v${stable} after git revert" "${actual}" "${status}" \
    "${started}" "$(( $(date +%s) - t0 ))" \
    "$(jq -nc --arg v "${stable}" --slurpfile s "${RAW_DIR}/split-rollback.json" '{model_version:$v, split:$s[0]}')" \
    "${LOG_DIR}/rollback-${RUN_TAG}.log"
  [[ "${status}" == "PASS" ]]
}

scenario_metrics() {
  local started t0 out="${METRICS_DIR}/prometheus-queries.txt"
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  : > "${out}"

  # Generate a fresh burst so the PromQL windows have samples from this run
  # (counters reset whenever the router pod is replaced).
  "${PY}" "${ROOT}/src/loadgen/loadgen.py" \
    --url "http://localhost:${INGRESS_NODE_PORT}" \
    --host "router.${APP_NAMESPACE}.${KSERVE_DOMAIN:-example.com}" \
    --requests 80 --concurrency 6 --customers 200 \
    --out "${METRICS_DIR}/traffic-metrics.csv" --json-out "${RAW_DIR}/traffic-metrics.json" \
    --label metrics >> "${LOG_DIR}/traffic-metrics.log" 2>&1 || warn "metrics burst had errors"
  sleep 6

  # promtool lives in the Prometheus image: one argv element per query, no shell
  # quoting games, and the raw text output is the evidence file.
  query() {
    local expr="$1"
    printf '### %s\n' "${expr}" >> "${out}"
    "${K[@]}" -n monitoring exec deploy/prometheus -- \
      promtool query instant http://localhost:9090 "${expr}" >> "${out}" 2>&1 || echo "QUERY-FAILED" >> "${out}"
    printf '\n' >> "${out}"
  }

  query 'histogram_quantile(0.95, sum by (le) (rate(router_request_duration_seconds_bucket[2m])))'
  query 'sum(rate(router_requests_total{outcome!="ok"}[2m])) / clamp_min(sum(rate(router_requests_total[2m])), 0.0001)'
  query 'router_shadow_agreement_ratio'
  query 'sum by (model_version) (increase(router_requests_total{outcome="ok"}[2m]))'
  query 'sum(increase(router_shadow_requests_total{outcome="ok"}[2m]))'

  local values latency error_rate agreement
  values=$("${PY}" "${ROOT}/scripts/lib/parse_promtool.py" "${out}")
  latency=$(printf '%s' "${values}" | jq -r '.latency_p95 // "n/a"')
  error_rate=$(printf '%s' "${values}" | jq -r '.error_ratio // "n/a"')
  agreement=$(printf '%s' "${values}" | jq -r '.agreement // "n/a"')

  local status=PASS
  grep -q 'QUERY-FAILED' "${out}" && status=FAIL
  grep -q 'no data' "${out}" && status=FAIL
  [[ "${latency}" != "n/a" ]] || status=FAIL

  record metrics "Prometheus returns latency p95, error ratio, agreement and per-version traffic" \
    "p95=${latency}s error_ratio=${error_rate} agreement=${agreement} (raw: results/metrics/prometheus-queries.txt)" \
    "${status}" "${started}" "$(( $(date +%s) - t0 ))" "${values}" \
    "${LOG_DIR}/metrics-${RUN_TAG}.log"
  [[ "${status}" == "PASS" ]]
}

scenario_up_noop() {
  local started t0 seconds status
  started=$(date -u +%Y-%m-%dT%H:%M:%SZ); t0=$(date +%s)
  bash "${ROOT}/scripts/up.sh" --noop-check >> "${LOG_DIR}/up-noop-${RUN_TAG}.log" 2>&1
  local rc=$?
  seconds=$(( $(date +%s) - t0 ))
  status=PASS
  (( rc == 0 )) || status=FAIL
  (( seconds <= 60 )) || status=FAIL
  record up-noop "re-running the bring-up on a healthy stack is a no-op under 60s" \
    "rc=${rc}, ${seconds}s" "${status}" "${started}" "${seconds}" \
    "$(jq -nc --argjson rc "${rc}" --argjson s "${seconds}" '{rc:$rc,seconds:$s}')" \
    "${LOG_DIR}/up-noop-${RUN_TAG}.log"
  [[ "${status}" == "PASS" ]]
}

run() {
  local name="$1"
  should_run "${name}" || return 0
  log "suite: ---- ${name} ----"
  local before="${FAILURES}"
  "scenario_${name//-/_}" || true
  if (( FAILURES == before )); then log "suite: ${name} PASS"; else log "suite: ${name} FAIL"; fi
}

# Always start from a deterministic baseline, then run the scenarios in order.
run baseline
run registry-aliases
run feast-online
run serving-ready
run shadow
should_run canary-10 && bash "${ROOT}/scripts/lib/stage.sh" 10 >> "${LOG_DIR}/canary-10-${RUN_TAG}.log" 2>&1 || true
should_run canary-50 && bash "${ROOT}/scripts/lib/stage.sh" 50 >> "${LOG_DIR}/canary-50-${RUN_TAG}.log" 2>&1 || true
should_run canary-100 && bash "${ROOT}/scripts/lib/stage.sh" 100 >> "${LOG_DIR}/canary-100-${RUN_TAG}.log" 2>&1 || true
for stage in canary-10 canary-50 canary-100; do
  if should_run "${stage}"; then
    status=$(jq -r '.status' "${RAW_DIR}/${stage}.json" 2>/dev/null || echo FAIL)
    [[ "${status}" == "PASS" ]] || FAILURES=$((FAILURES + 1))
  fi
done
run rollback
run metrics
run up-noop

# report before exiting so a failed run still leaves evidence
"${PY}" "${ROOT}/scripts/report.py" > "${LOG_DIR}/report-${RUN_TAG}.log" 2>&1 || true
tail -2 "${LOG_DIR}/report-${RUN_TAG}.log"

DURATION=$(( $(date +%s) - SUITE_START ))
log "suite: finished in ${DURATION}s with ${FAILURES} failure(s); evidence in results/"

if [[ "${MODE}" == "test" ]] && (( FAILURES > 0 )); then
  exit 1
fi
exit 0
