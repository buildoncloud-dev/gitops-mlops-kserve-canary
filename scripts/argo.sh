#!/usr/bin/env bash
# ArgoCD helper: trigger a sync, wait for it, and read application state.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

APP_NAME="churn-serving"

app_field() { kctx -n argocd get application "${APP_NAME}" -o jsonpath="$1" 2>/dev/null; }

synced_and_healthy() {
  [[ "$(app_field '{.status.sync.status}')" == "Synced" ]] \
    && [[ "$(app_field '{.status.health.status}')" == "Healthy" ]]
}

revision_matches() {
  local want="$1" got
  got=$(app_field '{.status.sync.revision}')
  [[ "${got}" == "${want}" ]]
}

case "${1:-sync}" in
  sync)
    target_sha="${2:-$(git -C "${ROOT}" rev-parse HEAD)}"
    log "argocd: requesting sync of ${APP_NAME} at ${target_sha:0:8}"
    kctx -n argocd patch application "${APP_NAME}" --type merge \
      -p '{"operation":{"sync":{"revision":"HEAD","prune":true}}}' >/dev/null
    poll 180 2 "argocd sync ${target_sha:0:8}" revision_matches "${target_sha}" || {
      kctx -n argocd get application "${APP_NAME}" -o yaml | head -40
      die "argocd did not sync to ${target_sha:0:8} within 180s"
    }
    poll 240 2 "argocd healthy" synced_and_healthy || die "argocd app is not Synced/Healthy"
    log "argocd: Synced + Healthy at $(app_field '{.status.sync.revision}' | cut -c1-8)"
    ;;
  status)
    printf 'sync=%s health=%s revision=%s\n' \
      "$(app_field '{.status.sync.status}')" \
      "$(app_field '{.status.health.status}')" \
      "$(app_field '{.status.sync.revision}' | cut -c1-8)"
    ;;
  wait)
    poll "${2:-240}" 2 "argocd healthy" synced_and_healthy || die "argocd app is not Synced/Healthy"
    ;;
  *)
    die "usage: argo.sh [sync|status|wait]"
    ;;
esac
