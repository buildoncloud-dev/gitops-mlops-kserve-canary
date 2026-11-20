#!/usr/bin/env bash
# Drive the canary 10 -> 50 -> 100 with traffic verification at every stage.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

FAILED=0
for pct in 10 50 100; do
  bash "${ROOT}/scripts/lib/stage.sh" "${pct}" || FAILED=1
done
log "canary: complete (failed=${FAILED})"
exit "${FAILED}"
