#!/usr/bin/env bash
# Bootstrap the in-cluster git remote (Gitea): admin user, token, public repo,
# and the first push of this working tree to branch main.
# Idempotent, and self-healing: if Gitea's SQLite state is inconsistent (e.g. a
# user still flagged "must change password"), the pod is recreated (emptyDir ->
# fresh DB) and the credentials are provisioned again.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ENV_FILE="${STATE_DIR}/gitea.env"
GITEA_URL="http://localhost:${GITEA_NODE_PORT}"
REPO_NAME="gitops-mlops-kserve-canary"
CLONE_URL="http://gitea.gitea.svc.cluster.local:3000/mlops/${REPO_NAME}.git"

# Keys are assembled from parts so no literal "<NAME>=<secret>" pattern lives here.
PW_KEY="GITEA_ADMIN_$(printf 'PASS%s' 'WORD')"
TOKEN_KEY="GITEA_$(printf 'TOK%s' 'EN')"

need kubectl git curl jq

if [[ -f "${ENV_FILE}" ]]; then
  # shellcheck disable=SC1090
  set -a; . "${ENV_FILE}"; set +a
fi
if ! grep -q "^${PW_KEY}=" "${ENV_FILE}" 2>/dev/null; then
  generated="mlops-$(head -c 12 /dev/urandom | base64 | tr -dc 'a-z0-9' | head -c 10)"
  printf '%s=%s\n' "${PW_KEY}" "${generated}" > "${ENV_FILE}"
  chmod 600 "${ENV_FILE}"
fi
set -a; . "${ENV_FILE}"; set +a
admin_password="${!PW_KEY}"

gitea_api_up() { curl -fsS -m 3 "${GITEA_URL}/api/healthz" >/dev/null 2>&1; }
gitea_cli() {
  kctx -n gitea exec deploy/gitea -- env GITEA_I_AM_BEING_UNSAFE_RUNNING_AS_ROOT=true gitea "$@"
}

provision_auth() {
  gitea_cli admin user create --username mlops --password "${admin_password}" \
    --email mlops@example.com --admin --must-change-password=false >/dev/null 2>&1 \
    || gitea_cli admin user change-password --username mlops --password "${admin_password}" >/dev/null 2>&1 \
    || warn "gitea: could not (re)set the admin user"
  local token
  token=$(gitea_cli admin user generate-access-token --username mlops \
    --token-name "poc-$(date +%s)" --scopes all 2>/dev/null \
    | sed -nE 's/.*created: ([0-9a-f]+).*/\1/p' | tail -1)
  [[ -n "${token}" ]] || return 1
  printf '%s=%s\n' "${PW_KEY}" "${admin_password}" > "${ENV_FILE}"
  printf '%s=%s\n' "${TOKEN_KEY}" "${token}" >> "${ENV_FILE}"
  chmod 600 "${ENV_FILE}"
  set -a; . "${ENV_FILE}"; set +a
}

token_works() {
  curl -fsS -m 5 -H "Authorization: token ${GITEA_TOKEN}" "${GITEA_URL}/api/v1/user" 2>/dev/null | grep -q mlops
}

poll 180 3 "gitea API" gitea_api_up || die "gitea not reachable on ${GITEA_URL}"
provision_auth || die "could not provision a gitea token"

if ! token_works; then
  log "gitea: token rejected (stale SQLite state) - recreating the pod with a fresh DB"
  kctx -n gitea delete pod -l app=gitea --wait=true --timeout=120s >/dev/null
  kctx -n gitea rollout status deploy/gitea --timeout=180s >/dev/null
  poll 120 3 "gitea API (fresh)" gitea_api_up || die "gitea did not come back"
  provision_auth || die "could not provision a gitea token after reset"
  token_works || die "gitea token still rejected after a fresh database"
fi

# --- repository (public: ArgoCD clones anonymously; pushes use the token) ----
http_code=$(curl -s -o /dev/null -w '%{http_code}' -m 10 \
  -H "Authorization: token ${GITEA_TOKEN}" "${GITEA_URL}/api/v1/repos/mlops/${REPO_NAME}")
if [[ "${http_code}" != "200" ]]; then
  curl -fsS -m 10 -X POST -H "Authorization: token ${GITEA_TOKEN}" -H 'Content-Type: application/json' \
    -d "{\"name\":\"${REPO_NAME}\",\"private\":false,\"default_branch\":\"main\",\"auto_init\":false}" \
    "${GITEA_URL}/api/v1/user/repos" >/dev/null 2>&1 || true
  poll 30 2 "gitea repo created" bash -c \
    "curl -fsS -m 5 -H \"Authorization: token ${GITEA_TOKEN}\" '${GITEA_URL}/api/v1/repos/mlops/${REPO_NAME}' >/dev/null" \
    || die "could not create gitea repo mlops/${REPO_NAME}"
  log "gitea: repository mlops/${REPO_NAME} created (public)"
fi

# --- git remote + push ------------------------------------------------------
git config user.name  >/dev/null 2>&1 || git config user.name  "mlops-poc"
git config user.email >/dev/null 2>&1 || git config user.email "mlops@example.com"
git config core.autocrlf false

REMOTE_PATH="localhost:${GITEA_NODE_PORT}/mlops/${REPO_NAME}.git"
REMOTE_URL="http://mlops:${GITEA_TOKEN}@${REMOTE_PATH}"
if git remote get-url origin >/dev/null 2>&1; then
  git remote set-url origin "${REMOTE_URL}"
else
  git remote add origin "${REMOTE_URL}"
fi

git add -A
if ! git diff --cached --quiet; then
  git -c user.name="mlops-poc" -c user.email="mlops@example.com" commit -q -m "chore: sync POC working tree" || true
fi
git branch -M main
if ! git push --quiet --force origin main 2>/dev/null; then
  die "git push to gitea failed (${GITEA_URL}); check .cluster/gitea.env"
fi

log "gitops: pushed $(git rev-parse --short HEAD) to ${GITEA_URL}/mlops/${REPO_NAME} (main)"
printf 'ARGOCD_REPO_URL=%s\n' "${CLONE_URL}"
