#!/usr/bin/env bash
# Static + unit tests. No cluster, no network, target: under 60 s.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PY=$(venv_py)
STARTED=$(date +%s)

log "test-unit: python syntax"
"${PY}" -m compileall -q "${ROOT}/src" "${ROOT}/scripts/lib" "${ROOT}/tests" || die "python syntax errors"

log "test-unit: pytest"
"${PY}" -m pytest "${ROOT}/tests/unit" -q --timeout=60 -p no:cacheprovider
rc=$?

log "test-unit: manifest/lint checks"
bash "${ROOT}/scripts/lint.sh" || rc=1

DURATION=$(( $(date +%s) - STARTED ))
log "test-unit: ${DURATION}s (budget 60s)"
(( DURATION <= 60 )) || warn "test-unit exceeded its 60s budget"
exit "${rc}"
