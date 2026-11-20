#!/usr/bin/env bash
# Create the pinned tooling virtualenv. Idempotent: a matching venv is reused.
#
# The venv lives on the Linux filesystem (~/.venvs/...) and .venv is a symlink.
# Reason: this repo usually sits under /mnt/d (Windows drvfs), where writing the
# ~15k files of scikit-learn + pandas + matplotlib takes minutes and can stall.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

VENV_REAL="${HOME}/.venvs/gitops-mlops-kserve-canary"
VENV_LINK="${ROOT}/.venv"
STAMP="${VENV_REAL}/.requirements.sha256"

if [[ -L "${VENV_LINK}" && "$(readlink -f "${VENV_LINK}")" == "${VENV_REAL}" && -x "${VENV_REAL}/bin/pip" ]]; then
  :
else
  rm -rf "${VENV_LINK}"
  mkdir -p "$(dirname "${VENV_REAL}")"
  ln -sfn "${VENV_REAL}" "${VENV_LINK}"
fi

if [[ -x "${VENV_REAL}/bin/python" && -x "${VENV_REAL}/bin/pip" && -f "${STAMP}" ]] \
   && [[ "$(sha256sum "${ROOT}/requirements-dev.txt" | cut -d' ' -f1)" == "$(cat "${STAMP}")" ]]; then
  log "venv: up to date ($( "${VENV_REAL}/bin/python" -V 2>&1 )) at ${VENV_REAL}"
  exit 0
fi

need python3
log "venv: creating ${VENV_REAL} (ext4; first run downloads ~250 MB of wheels)"
if [[ ! -x "${VENV_REAL}/bin/pip" ]]; then
  # Ubuntu's python3-venv/ensurepip is often absent; create the env without pip
  # and bootstrap pip from the official script instead of requiring apt.
  rm -rf "${VENV_REAL}"
  python3 -m venv --without-pip "${VENV_REAL}"
  curl -fsSL -m 180 https://bootstrap.pypa.io/get-pip.py -o "${STATE_DIR}/get-pip.py" \
    || die "cannot download get-pip.py (offline?)"
  "${VENV_REAL}/bin/python" "${STATE_DIR}/get-pip.py" --quiet || die "pip bootstrap failed"
fi

"${VENV_REAL}/bin/python" -m pip install --upgrade --quiet "pip==24.2" wheel
PIP_DEFAULT_TIMEOUT=60 "${VENV_REAL}/bin/python" -m pip install --quiet --timeout 60 --retries 3 \
  -r "${ROOT}/requirements-dev.txt" || die "pip install failed"
sha256sum "${ROOT}/requirements-dev.txt" | cut -d' ' -f1 > "${STAMP}"
log "venv: ready -> $( "${VENV_REAL}/bin/python" -c 'import sklearn, feast, mlflow, pandas; print("sklearn", sklearn.__version__, "| feast", feast.__version__, "| mlflow", mlflow.__version__)' )"
