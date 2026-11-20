#!/usr/bin/env bash
# Restore the deterministic demo baseline:
#   Production -> oldest version, Staging -> newest version, InferenceService at 0% canary.
# Used by `make fast-reset` and at the start of the scenario suite.
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

STABLE=$(bash "${ROOT}/scripts/lib/alias.sh" stable)
CHALLENGER=$(bash "${ROOT}/scripts/lib/alias.sh" challenger)
[[ -n "${STABLE}" && -n "${CHALLENGER}" ]] || die "no registered model versions (run 'make seed')"

bash "${ROOT}/scripts/lib/alias.sh" set Production "${STABLE}"
bash "${ROOT}/scripts/lib/alias.sh" set Staging "${CHALLENGER}"

bash "${ROOT}/scripts/promote.sh" --percent 100 --version "${STABLE}" --keep-aliases --quiet
log "baseline: stable=v${STABLE} (Production)  challenger=v${CHALLENGER} (Staging)  canary=off"
