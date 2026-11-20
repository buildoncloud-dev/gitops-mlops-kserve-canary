# Runbook

Everything below assumes WSL2 Ubuntu with Docker Desktop integration, run from
the repo root. `make help` lists every target.

## 0. First run (once per machine)

```bash
cp .env.example .env
make preflight     # tools, ports, memory, version matrix (<2 min)
```

`make preflight` fails fast on the three things that waste the most time:
a port already taken by something that is not this stack, an incompatible
Istio/Knative/KServe triple, or a Docker daemon that the cluster cannot reach.

## 1. Bring everything up

```bash
make up            # compose + venv + cluster + seed + images + GitOps + deploy
```

`make up` is **idempotent**: on a healthy stack it exits in ~2 s (verified by the
`up-noop` scenario). It prints a timing table with the budget for each phase and
writes `results/raw/up-timing.json`.

Cold bring-up on this laptop: see `results/summary.md` (measured, not estimated).

## 2. Run the demo / the tests

```bash
make demo          # narration, continues on failure, writes results/
make test          # same scenarios, exits non-zero on failure, writes results/ first
make test SCENARIO=canary-10    # single scenario, ~40 s
```

Evidence lands in `results/`:

| path | content |
|---|---|
| `summary.md` / `summary.json` | scenario table, timing, model metrics, shadow stats |
| `logs/` | timestamped stdout/stderr per scenario, cluster state dumps |
| `raw/` | per-scenario JSON (expected/actual/status/duration/details) |
| `metrics/` | traffic CSVs, shadow comparison JSONL, Prometheus query results |
| `charts/` | PNGs generated from those CSVs |
| `dashboards/` | Grafana dashboard JSON (also provisioned into Grafana) |
| `diagrams/` | Mermaid sources (+ PNG when a renderer is available) |

## 3. Promote a model manually

```bash
make promote CANARY=10 VERSION=2   # git commit + ArgoCD sync + KServe revision
make canary                        # 10 -> 50 -> 100 with verification
make rollback                      # git revert to the Previous alias, 100%
```

What to look at while it happens:

```bash
watch -n1 'kubectl -n ml-serving get isvc churn-predictor -o jsonpath="{.spec.predictor.containers[0].env[?(@.name==\"MODEL_VERSION\")].value} {.spec.predictor.canaryTrafficPercent}"; echo'
kubectl -n ml-serving get ksvc churn-predictor-predictor -o jsonpath='{range .status.traffic[*]}{.revisionName}={.percent}% {end}'
kubectl -n argocd get application churn-serving   # Synced/Healthy + revision
```

## 4. Inspect the platform

```bash
make status                       # one-screen state
open http://localhost:30300       # Grafana (anonymous admin)
kubectl -n ml-serving port-forward svc/churn-router 8081:8080   # /shadow/summary
curl -s localhost:8081/shadow/summary | jq
```

## Troubleshooting

| symptom | cause | fix |
|---|---|---|
| `no in-cluster route to the Docker host` | kind pods cannot reach the compose stack | `HOST_GATEWAY=<ip> make deploy`; check `docker network inspect kind` |
| InferenceService stuck `RevisionMissing` | Knative webhook not ready / image pull | `kubectl -n knative-serving get pods`; `results/logs/kserve.log` |
| `ImagePullBackOff` on `kube-rbac-proxy` | KServe 0.13 still references the deleted gcr.io image | patched by `scripts/cluster.sh` to `registry.k8s.io/...`; re-run `make cluster` |
| ArgoCD `ComparisonError` | Gitea pod restarted, repo gone | `bash scripts/gitops-bootstrap.sh` then `make argo` |
| canary split always 100/0 | host header does not match the KServe domain | `kubectl -n ml-serving get isvc -o jsonpath='{.status.url}'` and compare with `PRIMARY_HOST` in `gitops/apps/churn-inference/app.yaml` |
| `make promote` says "nothing to commit" | the manifest is already at that stage | promote a different stage, or `make rollback` first |
| venv creation stalls | `.venv` accidentally on `/mnt/d` (drvfs) | `rm -rf .venv && make venv` (it lives on ext4 under `~/.venvs/`) |

## 5. Reset / teardown

```bash
make fast-reset    # <30 s: restart router/shadow/prometheus, restore the 0% baseline
make clean         # delete the cluster + compose stack, keep results/
make clean-all     # also delete results/, .venv, .cache, local images
```

## Ports

| port | what |
|---|---|
| 5000 | MLflow |
| 4566 | LocalStack S3 |
| 5433 | Postgres |
| 6379 | Redis |
| 30080 | Istio ingress gateway (NodePort) - canary/shadow traffic |
| 30030 | Gitea |
| 30300 | Grafana |
| 5001 | local OCI registry |
