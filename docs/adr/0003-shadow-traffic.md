# ADR 0003 - Shadow traffic by mirroring in the router, not in Istio

- **Status:** accepted
- **Date:** 2026-11-20

## Context

Shadow traffic means: send a copy of every production request to the challenger,
never let the answer reach the user, and compare the two predictions. The naive
implementation is an Istio `VirtualService` with `mirror:`.

In KServe **Serverless** mode Knative generates that VirtualService itself, on the
`knative-serving/knative-ingress-gateway`, for the InferenceService host
(`churn-predictor.ml-serving.example.com`). Adding a second VirtualService for the
same host on the same gateway makes Istio's behaviour undefined (conflicting
route configs), and a `mirror` attached to the Knative-owned route cannot be
managed by ArgoCD without fighting Knative's reconciler.

## Decision

Mirror in the **router** (`src/router/app.py`): the request that already goes to
the canary-split gateway is duplicated asynchronously to `churn-shadow` (a plain
Deployment pinned to the `Staging` alias). The router records, per request:

- primary and shadow model versions,
- both probabilities, `|Δp|`, and label agreement,
- a sliding window of the last 200 comparisons (agreement, p95 `|Δp|`, PSI).

## Why this is still honest shadow traffic

- The mirror sees the **same inputs** (customer id) and the same feature store, so
  the comparison is apples to apples.
- Mirroring happens on 100% of requests, not a sample; the window is only for the
  reported aggregates.
- It does not perturb the canary split: the primary call still goes through
  Knative's weight-based routing.

## Trade-offs

- The mirror is application-level, so it adds ~1 RTT of upstream work per request
  in a background thread. `MIRROR_ENABLED=false` switches it off.
- If the router dies, shadow evidence stops but serving is unaffected (the
  primary path is the router's only synchronous dependency).
- An Istio-native mirror would be cheaper (sidecar-level copy) and would survive a
  router restart. It is the right choice for **RawDeployment** mode, where the
  VirtualService belongs to us; ADR 0001 explains why this POC is Serverless.
- The measured agreement is between two different model families (logistic
  regression vs gradient boosting), so ~0.9 is a *sensible* value, not a target.
