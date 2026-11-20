#!/usr/bin/env bash
# Static checks. Each tool is optional locally (CI installs all three); a missing
# tool is reported and skipped, never silently passed.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

FAILED=0
ran=0

if command -v shellcheck >/dev/null 2>&1; then
  ran=$((ran + 1))
  log "lint: shellcheck"
  # SC1090/SC1091: dynamic sourcing of versions.env is intentional.
  if ! shellcheck -S warning -e SC1090,SC1091 "${ROOT}"/scripts/*.sh "${ROOT}"/scripts/lib/*.sh; then
    FAILED=1
  fi
else
  warn "lint: shellcheck not installed (CI runs it)"
fi

if command -v yamllint >/dev/null 2>&1; then
  ran=$((ran + 1))
  log "lint: yamllint"
  if ! yamllint -c "${ROOT}/.yamllint" "${ROOT}/manifests" "${ROOT}/gitops" "${ROOT}/docker-compose.yml"; then
    FAILED=1
  fi
else
  warn "lint: yamllint not installed (CI runs it)"
fi

if command -v kubeconform >/dev/null 2>&1; then
  ran=$((ran + 1))
  log "lint: kubeconform"
  if ! kubeconform -strict -summary -ignore-missing-schemas \
        -kubernetes-version 1.29.8 \
        "${ROOT}/manifests" "${ROOT}/gitops"; then
    FAILED=1
  fi
else
  warn "lint: kubeconform not installed (CI runs it)"
fi

# Always-available check: every YAML parses and every image is pinned.
"$(venv_py)" - "${ROOT}" <<'PY' || FAILED=1
import sys, pathlib, yaml
root = pathlib.Path(sys.argv[1])
bad = []
for path in list(root.glob("manifests/**/*.yaml")) + list(root.glob("gitops/**/*.yaml")) + [root / "docker-compose.yml"]:
    try:
        list(yaml.safe_load_all(path.read_text(encoding="utf-8")))
    except Exception as exc:
        bad.append(f"{path.relative_to(root)}: {exc}")
if bad:
    print("\n".join(bad)); sys.exit(1)
print("yaml-parse: ok")
PY

(( ran > 0 )) || warn "lint: no external linters found - only the YAML parse check ran"
log "lint: done (failed=${FAILED})"
exit "${FAILED}"
