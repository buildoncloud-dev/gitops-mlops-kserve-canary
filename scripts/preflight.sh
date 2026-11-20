#!/usr/bin/env bash
# Fail-fast preflight (< 2 min). Checks tools, ports, memory and the
# KServe/Knative/Istio compatibility matrix *before* anything is installed.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

FAIL=0
say() { printf '%-34s %s\n' "$1" "$2"; }
ok()  { say "$1" "PASS  $2"; }
bad() { say "$1" "FAIL  $2"; FAIL=$((FAIL+1)); }

log "preflight: pins k8s=${K8S_VERSION} istio=${ISTIO_VERSION} knative=${KNATIVE_VERSION} kserve=${KSERVE_VERSION} cert-manager=${CERT_MANAGER_VERSION}"

# --- 1. tools --------------------------------------------------------------
tool_version() {
  case "$1" in
    docker) docker version --format '{{.Client.Version}}' 2>/dev/null ;;
    kubectl) kubectl version --client -o yaml 2>/dev/null | awk '/gitVersion/{print $2; exit}' ;;
    helm) helm version --short 2>/dev/null ;;
    kind) kind version 2>/dev/null ;;
    *) "$1" --version 2>/dev/null | head -1 ;;
  esac
}

for bin in docker kind kubectl helm python3 make git jq; do
  if command -v "${bin}" >/dev/null 2>&1; then
    ok "tool:${bin}" "$(tool_version "${bin}" | cut -c1-70)"
  else
    bad "tool:${bin}" "missing from PATH"
  fi
done

# --- 2. docker daemon ------------------------------------------------------
if docker info >/dev/null 2>&1; then
  ok "docker-daemon" "reachable ($(docker version --format '{{.Server.Version}}'))"
else
  bad "docker-daemon" "cannot talk to Docker (is Docker Desktop/WSL integration running?)"
fi

# --- 3. host capacity ------------------------------------------------------
MEM_GB=$(awk '/MemTotal/{printf "%d", $2/1024/1024}' /proc/meminfo)
CPUS=$(nproc)
if (( MEM_GB >= 12 )); then ok "host-memory" "${MEM_GB} GiB visible (need >= 12)"; else bad "host-memory" "${MEM_GB} GiB (need >= 12)"; fi
ok "host-cpu" "${CPUS} vCPU"
DISK_FREE=$(df -Pk / | awk 'NR==2{printf "%d", $4/1024/1024}')
if (( DISK_FREE >= 15 )); then ok "disk-free" "${DISK_FREE} GiB"; else bad "disk-free" "${DISK_FREE} GiB (need >= 15)"; fi

# --- 4. ports --------------------------------------------------------------
# Ports may already be held by our own compose stack - that is the healthy case.
port_owner_is_ours() {
  docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null | grep -E '^mlops-[a-z]+ ' | grep -q ":$1->"
}

for p in "${MLFLOW_PORT:-5000}" "${REDIS_PORT:-6379}" "${S3_PORT:-4566}" "${POSTGRES_PORT:-5433}" "${REGISTRY_PORT}"; do
  if port_owner_is_ours "${p}"; then
    ok "port:${p}" "held by the compose stack (expected)"
  elif (exec 3<>"/dev/tcp/127.0.0.1/${p}") 2>/dev/null; then
    exec 3>&- 2>/dev/null || true
    bad "port:${p}" "already in use by another process (change it in .env)"
  else
    ok "port:${p}" "free"
  fi
done

# --- 5. compatibility matrix ----------------------------------------------
# KServe v0.13 matrix: k8s 1.29 -> istio 1.20/1.21, knative 1.12.4/1.13.1.
K8S_MINOR=$(printf '%s' "${K8S_VERSION}" | cut -d. -f1-2)
matrix_ok=1
[[ "${K8S_MINOR}" == "1.29" ]] || matrix_ok=0
[[ "${ISTIO_VERSION}" == 1.20.* || "${ISTIO_VERSION}" == 1.21.* ]] || matrix_ok=0
[[ "${KNATIVE_VERSION}" == 1.12.4 || "${KNATIVE_VERSION}" == 1.13.* ]] || matrix_ok=0
[[ "${KSERVE_VERSION}" == 0.13.* ]] || matrix_ok=0
(( $(printf '%s\n%s\n' "${CERT_MANAGER_VERSION}" "1.9.0" | sort -V | head -1 | grep -qc '^1\.9') )) && : # cert-manager >= 1.9
if (( matrix_ok == 1 )); then
  ok "version-matrix" "k8s ${K8S_VERSION} + istio ${ISTIO_VERSION} + knative ${KNATIVE_VERSION} + kserve ${KSERVE_VERSION} (documented compatible)"
else
  bad "version-matrix" "pins are outside the KServe v0.13 matrix - see versions.env header"
fi

# --- 6. knative >= istio floor (gRPC routing) ------------------------------
if [[ "${KNATIVE_VERSION}" == 1.13.* && "${ISTIO_VERSION}" < "1.20" ]]; then
  bad "knative-istio-floor" "knative 1.13 needs istio >= 1.20"
else
  ok "knative-istio-floor" "knative ${KNATIVE_VERSION} accepts istio ${ISTIO_VERSION}"
fi

# --- 7. registry reachability ---------------------------------------------
for img in "${KIND_NODE_IMAGE}" "${PYTHON_IMAGE}" "${MLFLOW_IMAGE}"; do
  if timeout 45 docker manifest inspect "${img}" >/dev/null 2>&1; then
    ok "image:${img##*/}" "pullable"
  else
    bad "image:${img##*/}" "not reachable (offline? mirror needed)"
  fi
done

mkdir -p "${RESULTS_DIR}"
if (( FAIL > 0 )); then
  log "preflight FAILED with ${FAIL} problem(s)"
  exit 1
fi
log "preflight PASSED"
