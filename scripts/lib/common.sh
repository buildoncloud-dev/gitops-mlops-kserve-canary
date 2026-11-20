#!/usr/bin/env bash
# Shared shell helpers: version pins, state dirs, logging, polling.
# Every script in scripts/ sources this file and runs with `set -euo pipefail`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
export ROOT
# Every script runs from the repo root, so relative paths in docs/commands behave.
cd "${ROOT}"

# Scripts may run from cron/CI where ~/.local/bin is not on PATH (helm, kind live there).
export PATH="${HOME}/.local/bin:/usr/local/bin:${PATH}"

# Pinned versions (single source of truth).
# shellcheck disable=SC1091
set -a; . "${ROOT}/versions.env"; set +a

# Local overrides (never committed).
if [[ -f "${ROOT}/.env" ]]; then
  # shellcheck disable=SC1091
  set -a; . "${ROOT}/.env"; set +a
else
  echo "WARN: .env missing - run 'cp .env.example .env' (using .env.example defaults)" >&2
  set -a; . "${ROOT}/.env.example"; set +a
fi

export STATE_DIR="${ROOT}/.cluster"
export RESULTS_DIR="${ROOT}/results"
export LOG_DIR="${RESULTS_DIR}/logs"
export RAW_DIR="${RESULTS_DIR}/raw"
export METRICS_DIR="${RESULTS_DIR}/metrics"
export CHART_DIR="${RESULTS_DIR}/charts"
export DIAGRAM_DIR="${RESULTS_DIR}/diagrams"
export DASHBOARD_DIR="${RESULTS_DIR}/dashboards"
export TERMINAL_DIR="${RESULTS_DIR}/terminal"
mkdir -p "${STATE_DIR}" "${LOG_DIR}" "${RAW_DIR}" "${METRICS_DIR}" "${CHART_DIR}" \
         "${DIAGRAM_DIR}" "${DASHBOARD_DIR}" "${TERMINAL_DIR}"

export APP_NAMESPACE="${APP_NAMESPACE:-ml-serving}"
export MODEL_NAME="${MODEL_NAME:-churn-classifier}"
export MLFLOW_TRACKING_URI="${MLFLOW_TRACKING_URI:-http://localhost:${MLFLOW_PORT:-5000}}"
export KIND_CLUSTER="${KIND_CLUSTER:-mlops}"
export GITEA_NODE_PORT="${GITEA_NODE_PORT:-30030}"
export INGRESS_NODE_PORT="${INGRESS_NODE_PORT:-30080}"
export GRAFANA_NODE_PORT="${GRAFANA_NODE_PORT:-30300}"

# --- logging ---------------------------------------------------------------
TS() { date -u +%Y-%m-%dT%H:%M:%SZ; }
log()  { printf '[%s] %s\n' "$(TS)" "$*"; }
warn() { printf '[%s] WARN: %s\n' "$(TS)" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(TS)" "$*" >&2; exit 1; }

need() {
  for bin in "$@"; do
    command -v "${bin}" >/dev/null 2>&1 || die "required binary missing: ${bin}"
  done
}

# poll <timeout_s> <interval_s> <description> <command...>
# Returns 0 as soon as the command succeeds, 1 on timeout. Never sleeps blindly.
poll() {
  local timeout="$1" interval="$2" desc="$3"; shift 3
  local start elapsed
  start=$(date +%s)
  while true; do
    if "$@" >/dev/null 2>&1; then
      elapsed=$(( $(date +%s) - start ))
      log "OK (${elapsed}s): ${desc}"
      return 0
    fi
    elapsed=$(( $(date +%s) - start ))
    if (( elapsed >= timeout )); then
      warn "TIMEOUT after ${elapsed}s: ${desc}"
      return 1
    fi
    sleep "${interval}"
  done
}

# poll_logged: same as poll but captures the command output into the scenario log.
poll_logged() {
  local timeout="$1" interval="$2" desc="$3"; shift 3
  local start elapsed out
  start=$(date +%s)
  while true; do
    if out=$("$@" 2>&1); then
      log "OK ($(( $(date +%s) - start ))s): ${desc}"
      [[ -n "${out}" ]] && printf '%s\n' "${out}"
      return 0
    fi
    elapsed=$(( $(date +%s) - start ))
    if (( elapsed >= timeout )); then
      warn "TIMEOUT after ${elapsed}s: ${desc}"
      [[ -n "${out:-}" ]] && printf '%s\n' "${out}" >&2
      return 1
    fi
    sleep "${interval}"
  done
}

kctx() { kubectl --context "kind-${KIND_CLUSTER}" "$@"; }

cluster_exists() {
  kind get clusters 2>/dev/null | grep -qx "${KIND_CLUSTER}"
}

# Redact local secrets from anything written under results/.
# Indirect expansion keeps secret values out of this file's literals.
redact() {
  local s name val
  s=$(cat)
  for name in POSTGRES_PASSWORD S3_SECRET_KEY GITEA_ADMIN_PASSWORD GITEA_TOKEN; do
    val="${!name:-}"
    if [[ -n "${val}" ]]; then s="${s//${val}/***}"; fi
  done
  printf '%s\n' "${s}"
}

# venv python (created by `make venv`)
venv_py() {
  [[ -x "${ROOT}/.venv/bin/python" ]] || die ".venv missing - run 'make venv'"
  printf '%s\n' "${ROOT}/.venv/bin/python"
}
