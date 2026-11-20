# ADR 0004 - Local substitutes and what they change

- **Status:** accepted
- **Date:** 2026-11-20

## Context

No paid cloud; the whole platform must run on Windows 11 + WSL2 with 16 GB. Each
substitute below was chosen to keep the *interfaces* identical to the managed
service it replaces, so the demo exercises the same code paths.

| Production | Local substitute | Interface kept | What changes |
|---|---|---|---|
| EKS/GKE + Managed Service | kind (k8s 1.29.8, single node) | Kubernetes API, CRDs | no cloud LB (NodePort), no multi-AZ |
| S3 | **LocalStack S3** (3.5.0) | S3 API (boto3, `MLFLOW_S3_ENDPOINT_URL`) | no lifecycle policies, no IAM |
| MinIO | *not used* | - | MinIO community images were removed from Docker Hub/Quay (404/401 verified 2026-11-20); LocalStack is the documented local S3 substitute in the project rules |
| RDS | Postgres 16.4 in compose | SQL | no backups, no HA |
| ElastiCache | Redis 7.4 in compose | RESP | 256 MB `allkeys-lru`, no persistence |
| GitHub + Actions | Gitea in-cluster + host scripts | git HTTP, PR-less | push to `main`, no branch protection |
| ECR | `kind-registry` on `localhost:5001` | OCI registry | no scanning/signing (see SLSA POC) |
| Grafana Cloud | Prometheus + Grafana in-cluster | PromQL, dashboard JSON | no long-term storage, no image renderer |

## Consequences

- **Compose -> cluster networking is the fragile part.** kind pods reach the
  compose stack through the Docker bridge gateway; `scripts/deploy.sh` probes
  (`172.18.0.1`, `172.17.0.1`) from inside a pod and writes the working address
  into an EndpointSlice (`manifests/local/compose-bridge.yaml.tmpl`). On a
  different Docker setup (rootless, custom bridge) `HOST_GATEWAY` must be set.
- **Gitea uses an emptyDir volume.** A Gitea pod restart loses the repo; the
  bootstrap script re-pushes it idempotently. Acceptable for a POC, not for a
  shared environment.
- **No TLS anywhere.** Istio runs without a CA, MLflow without auth. The POC is
  single-user and local; `make clean` removes it.
