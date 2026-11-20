# Blog outline: "Promoting a model without lying to yourself"

Working title. ~1,800 words, one diagram, three tables, two failure stories.
Every number comes from `results/summary.json` of the last `make test` run.

## 1. The gap nobody demos (150 words)

- Tutorials stop at `mlflow.log_model`. Production starts there.
- The two questions that matter: *what is serving right now* and *how do I undo it
  in under a minute*.
- Thesis: put the registry in charge of **which** model, Git in charge of **what is
  deployed**, and measure the rollout on the response path.

## 2. The 90-second architecture (250 words + diagram)

- MLflow 2.16 + Postgres + S3-compatible store; Feast 0.40 with Redis.
- KServe 0.13 serverless: Knative 1.13 revisions, Istio 1.21 gateway.
- Router = canary front door + shadow mirror + Prometheus surface.
- ArgoCD 2.12 watches Gitea every 10s.
- Diagram: `docs/diagrams/architecture.mmd` (rendered into `results/diagrams/`).

## 3. Promotion as two rewritten lines (300 words)

- `promote.sh` reads the `Staging` alias, rewrites `MODEL_VERSION` and
  `canaryTrafficPercent`, commits, pushes.
- Why not Argo Rollouts / Flagger: two controllers fighting over the same weights,
  and the analysis runs mutate state outside Git.
- Show the diff. Two lines. Reviewable.
- Table: phase timings (git push / ArgoCD sync / revision ready) from
  `results/raw/promotion-*.json`.

## 4. Proving the split (350 words + table)

- 300 requests per stage through the *public* path, `X-Model-Version` header.
- Measured: 10% stage 6.67/93.33, 50% stage 51.67/48.33, 100% stage 100/0.
- Why tolerance ±6pp at n=300 (binomial sd ≈ 1.7pp, 3σ ≈ 5pp).
- The trap: `canaryTrafficPercent: 0` pins traffic to the *previous* revision in
  KServe 0.13. Cost me an hour; now a README limitation.

## 5. Shadow traffic without a second VirtualService (300 words)

- Knative owns the VirtualService for the InferenceService host; adding `mirror:`
  to it is undefined behaviour.
- Router mirrors 100% of requests in a background thread, compares labels and
  probabilities, writes JSONL + Prometheus.
- Numbers: 2,004 comparisons, agreement ~0.90, PSI, p95 |Δp|.
- What "agreement 0.90" means and what it does not (two model families, one
  dataset; not a quality metric for v2 alone).

## 6. Two failures worth publishing (250 words)

1. `kube-rbac-proxy:v0.13.1` disappeared from `gcr.io` → repointed to
   `registry.k8s.io`; pinned image + patch in `cluster.sh`.
2. MinIO community images vanished → LocalStack S3; same boto3 code path, recorded
   as an ADR instead of a silent swap.

## 7. Rollback and the numbers that make it credible (200 words)

- `Previous` alias → Git revert → 200 requests → 100% on v1.
- Time from `git revert` to first v1 response.
- Why the alias moves *after* 100%, not before.

## 8. What I would change for production (200 words)

- Management vs workload cluster for ArgoCD.
- 30-minute windows + SLO gate before promotion.
- Image signing, model provenance, per-revision cost.
- Managed equivalents table (EKS/GKE/AKS).

## Call to action

- Repo link, `make demo` in ~10 minutes on a 16 GB laptop.
- Ask readers to break it: which failure mode would they add to the suite?

## Social draft (280 chars)

> Promoted a churn model 10→50→100% through Git yesterday.
> Measured: 6.67/93.33, 51.67/48.33, 100/0 on 300 requests per stage.
> Shadow: 2,004 comparisons, 0.90 label agreement.
> Rollback: one `git revert`.
> KServe + Knative + ArgoCD + MLflow + Feast, all local on kind.
