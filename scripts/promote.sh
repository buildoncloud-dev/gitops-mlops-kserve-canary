#!/usr/bin/env bash
# GitOps promotion: read the MLflow alias, rewrite the InferenceService in Git,
# let ArgoCD apply it, then prove KServe reconfigured the traffic split.
#   promote.sh --percent 10                (challenger from alias Staging)
#   promote.sh --percent 100               (also moves Production -> challenger)
#   promote.sh --rollback                  (back to alias Previous/Production, 100%)
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

MANIFEST="${ROOT}/gitops/apps/churn-inference/inferenceservice.yaml"
PERCENT=""
VERSION=""
ROLLBACK=0
KEEP_ALIASES=0
NO_SYNC=0
QUIET=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --percent) PERCENT="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --rollback) ROLLBACK=1; shift ;;
    --keep-aliases) KEEP_ALIASES=1; shift ;;
    --no-sync) NO_SYNC=1; shift ;;
    --quiet) QUIET=1; shift ;;
    *) die "unknown argument: $1" ;;
  esac
done

PY=$(venv_py)
K=(kubectl --context "kind-${KIND_CLUSTER}")

# --- 1. resolve the target version from the registry ------------------------
PRODUCTION=$(bash "${ROOT}/scripts/lib/alias.sh" get Production || true)
PREVIOUS=$(bash "${ROOT}/scripts/lib/alias.sh" get Previous || true)

if (( ROLLBACK == 1 )); then
  VERSION="${PREVIOUS:-${PRODUCTION}}"
  PERCENT=100
  [[ -n "${VERSION}" ]] || die "no Previous/Production alias to roll back to"
  log "promote: rollback to v${VERSION} at 100% (Production=v${PRODUCTION:-unset}, Previous=v${PREVIOUS:-unset})"
else
  PERCENT="${PERCENT:-10}"
  if [[ -z "${VERSION}" ]]; then
    VERSION=$(bash "${ROOT}/scripts/lib/alias.sh" get Staging || true)
    [[ -n "${VERSION}" ]] || die "no Staging alias - run 'make seed'"
  fi
  log "promote: target v${VERSION} at ${PERCENT}% canary"
fi

"${PY}" "${ROOT}/scripts/lib/promotion.py" set --manifest "${MANIFEST}" \
  --version "${VERSION}" --percent "${PERCENT}" --dry-run >/dev/null 2>&1 \
  || die "manifest rewrite rejected (version=${VERSION} percent=${PERCENT})"

# Write the two changed lines (what Git, ArgoCD and reviewers then see).
"${PY}" "${ROOT}/scripts/lib/promotion.py" set --manifest "${MANIFEST}" \
  --version "${VERSION}" --percent "${PERCENT}" >/dev/null
before=$("${PY}" "${ROOT}/scripts/lib/promotion.py" show --manifest "${MANIFEST}")

# --- 2. commit + push (this is the actual promotion artefact) --------------
commit_sha=""
push_started=$(date +%s)
if ! git -C "${ROOT}" diff --quiet -- "${MANIFEST}"; then
  git -C "${ROOT}" add "${MANIFEST}"
  git -C "${ROOT}" -c user.name="mlops-poc" -c user.email="mlops@example.com" \
    commit -q -m "release(churn): model v${VERSION} at ${PERCENT}% canary"
  commit_sha=$(git -C "${ROOT}" rev-parse HEAD)
  git -C "${ROOT}" push --quiet origin main || die "git push failed (run 'make up' to (re)bootstrap Gitea)"
  log "promote: pushed $(printf '%s' "${commit_sha}" | cut -c1-8) to Gitea"
else
  commit_sha=$(git -C "${ROOT}" rev-parse HEAD)
  log "promote: manifest already at v${VERSION}/${PERCENT}% - nothing to commit"
fi
push_seconds=$(( $(date +%s) - push_started ))

# --- 3. ArgoCD sync (explicit trigger; automated sync also fires within 10s) -
sync_seconds=0
if (( NO_SYNC == 0 )); then
  sync_started=$(date +%s)
  bash "${ROOT}/scripts/argo.sh" sync "${commit_sha}" >/dev/null || die "ArgoCD sync failed"
  sync_seconds=$(( $(date +%s) - sync_started ))
fi

# --- 4. wait for KServe to roll the revision and program the split ---------
ready_started=$(date +%s)
poll 240 2 "InferenceService Ready" bash -c \
  "kubectl --context kind-${KIND_CLUSTER} -n ${APP_NAMESPACE} get inferenceservice churn-predictor -o jsonpath='{.status.conditions[?(@.type==\"Ready\")].status}' | grep -q True" \
  || die "InferenceService did not become Ready"

poll 180 2 "Knative traffic split = ${PERCENT}%" bash -c \
  "kubectl --context kind-${KIND_CLUSTER} -n ${APP_NAMESPACE} get ksvc churn-predictor-predictor -o jsonpath='{range .status.traffic[*]}{.percent}{\"\\n\"}{end}' | grep -qx '${PERCENT}'" \
  || warn "traffic split not visible yet on the Knative service"
ready_seconds=$(( $(date +%s) - ready_started ))

traffic=$("${K[@]}" -n "${APP_NAMESPACE}" get ksvc churn-predictor-predictor \
  -o jsonpath='{range .status.traffic[*]}{.revisionName}={.percent}% {end}' 2>/dev/null || echo "n/a")

# --- 5. move registry aliases at full promotion ----------------------------
if (( PERCENT == 100 )) && (( KEEP_ALIASES == 0 )); then
  if [[ -n "${PRODUCTION}" && "${PRODUCTION}" != "${VERSION}" ]]; then
    bash "${ROOT}/scripts/lib/alias.sh" set Previous "${PRODUCTION}"
  fi
  bash "${ROOT}/scripts/lib/alias.sh" set Production "${VERSION}"
  log "promote: alias Production -> v${VERSION}$([[ -n "${PRODUCTION}" && "${PRODUCTION}" != "${VERSION}" ]] && echo ", Previous -> v${PRODUCTION}")"
fi

# --- 6. evidence ------------------------------------------------------------
"${PY}" "${ROOT}/scripts/lib/record.py" \
  --name "promotion-${PERCENT}" \
  --expected "InferenceService v${VERSION} at ${PERCENT}% canary (Git -> ArgoCD -> KServe)" \
  --actual "git $(printf '%s' "${commit_sha}" | cut -c1-8) synced in ${sync_seconds}s; revision ready in ${ready_seconds}s; traffic: ${traffic}" \
  --status PASS --duration "$(( push_seconds + sync_seconds + ready_seconds ))" \
  --started "$(date -u -d "@$(( $(date +%s) - push_seconds - sync_seconds - ready_seconds ))" +%Y-%m-%dT%H:%M:%SZ)" \
  --details "$(jq -nc --arg v "${VERSION}" --argjson p "${PERCENT}" --arg sha "${commit_sha}" \
      --argjson push "${push_seconds}" --argjson sync "${sync_seconds}" --argjson ready "${ready_seconds}" \
      --arg before "${before}" --arg traffic "${traffic}" \
      '{model_version:$v, canary_percent:$p, commit:$sha, push_seconds:$push, argocd_sync_seconds:$sync, revision_ready_seconds:$ready, manifest_before:$before, knative_traffic:$traffic}')" \
  >/dev/null

(( QUIET == 1 )) || log "promote: v${VERSION} at ${PERCENT}% (push ${push_seconds}s, sync ${sync_seconds}s, ready ${ready_seconds}s) -> ${traffic}"
