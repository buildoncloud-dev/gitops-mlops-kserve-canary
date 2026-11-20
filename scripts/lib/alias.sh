#!/usr/bin/env bash
# MLflow model-alias helpers (the registry is the source of truth for promotion).
#   alias.sh get  <alias>          -> prints the version, exit 1 if unset
#   alias.sh set  <alias> <version>
#   alias.sh delete <alias>
#   alias.sh versions              -> all versions, ascending, one per line
#   alias.sh stable|challenger     -> oldest / newest registered version
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

need curl jq
API="${MLFLOW_TRACKING_URI}/api/2.0/mlflow/registered-models"

case "${1:-}" in
  get)
    curl -fsS -m 10 "${API}/alias?name=${MODEL_NAME}&alias=${2}" 2>/dev/null | jq -r '.model_version.version // empty'
    ;;
  set)
    curl -fsS -m 10 -X POST -H 'Content-Type: application/json' \
      -d "{\"name\":\"${MODEL_NAME}\",\"alias\":\"${2}\",\"version\":\"${3}\"}" \
      "${API}/alias" >/dev/null
    ;;
  delete)
    curl -fsS -m 10 -X DELETE -H 'Content-Type: application/json' \
      -d "{\"name\":\"${MODEL_NAME}\",\"alias\":\"${2}\"}" \
      "${API}/alias" >/dev/null 2>&1 || true
    ;;
  versions)
    curl -fsS -m 10 "${API}/get?name=${MODEL_NAME}" | jq -r '[.registered_model.latest_versions[].version | tonumber] | sort | .[]'
    ;;
  by-tag)
    # Newest model version carrying tag version_tag=<arg> (v1 or v2).
    curl -fsS -m 10 -G "${MLFLOW_TRACKING_URI}/api/2.0/mlflow/model-versions/search" \
      --data-urlencode "filter=name='${MODEL_NAME}'" | jq -r --arg tag "${2}" '
        [.model_versions[] | select(any(.tags[]?; .key == "version_tag" and .value == $tag)) | .version | tonumber]
        | max // empty'
    ;;
  stable)
    bash "${BASH_SOURCE[0]}" by-tag v1
    ;;
  challenger)
    bash "${BASH_SOURCE[0]}" by-tag v2
    ;;
  old-stable)
    bash "${BASH_SOURCE[0]}" versions | head -1
    ;;
  newest)
    bash "${BASH_SOURCE[0]}" versions | tail -1
    ;;
  *)
    die "usage: alias.sh [get|set|delete|versions|by-tag|stable|challenger|old-stable|newest]"
    ;;
esac
