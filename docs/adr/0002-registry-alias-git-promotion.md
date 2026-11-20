# ADR 0002 - The registry is the source of truth, Git is the deployment record

- **Status:** accepted
- **Date:** 2026-11-20

## Context

A model promotion has two facts to record: *which model version is good enough*
(a registry concern) and *what is deployed right now* (a Git concern). Teams that
pick one of them end up with either an audit gap (Git only: no metrics/lineage)
or an unreviewable deploy (registry only: no diff, no rollback).

## Decision

1. **MLflow aliases** (`Production`, `Staging`, `Previous`) decide *which* model
   version is the candidate.
2. `scripts/promote.sh` reads the alias, rewrites exactly two lines of
   `gitops/apps/churn-inference/inferenceservice.yaml`
   (`MODEL_VERSION`, `canaryTrafficPercent`), commits, and pushes to Gitea.
3. **ArgoCD** (automated sync, `timeout.reconciliation: 10s`) applies the
   InferenceService. Nothing in the demo runs `kubectl apply` against the
   InferenceService; `scripts/deploy.sh` only applies the ArgoCD `Application`.
4. The alias moves to `Production` only at the `100%` stage; the previous version
   stays addressable as `Previous`, which is what rollback reads.

## Why not Argo Rollouts / Flagger

Both implement canary by manipulating a workload's replica count or a service
mesh split. With KServe the split is already a first-class field of the model
object, and Knative revisions are immutable. Adding a rollout controller would
mean two controllers fighting over the same traffic weights, and the Git diff
would no longer be the deploy record (`analysis` runs would mutate state outside
Git).

## Trade-offs

- The promotion commit is made by the CI script, not by a human, so the review
  happens on the PR that changes the *policy* (thresholds, stages), not on every
  promotion. For regulated environments the same script can open a PR instead of
  pushing to `main`; the manifest diff is identical.
- Two sources of truth are still two: if someone edits the InferenceService in
  the cluster, ArgoCD self-heals it back within 10 s. That is intentional.
- The registry alias and the Git manifest can drift for the seconds between the
  commit and the sync. The demo measures that window
  (`push_seconds`, `argocd_sync_seconds`, `revision_ready_seconds` in
  `results/raw/promotion-*.json`) instead of hiding it.
