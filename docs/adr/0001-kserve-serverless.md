# ADR 0001 - KServe Serverless as the model serving layer

- **Status:** accepted
- **Date:** 2026-11-20
- **Context:** the POC must demonstrate canary promotion *by revision* and shadow
  traffic for a scikit-learn model, on one laptop, with a GitOps control plane.

## Decision

Use **KServe v0.13.0 in Serverless mode** (Knative Serving 1.13.1 + net-istio,
Istio 1.21.3), with a **custom predictor** container implementing the KServe V1
protocol (`/v1/models/churn:predict`).

## Why KServe Serverless

| Option | Canary | Shadow | Ops cost here | Verdict |
|---|---|---|---|---|
| KServe Serverless (Knative) | `canaryTrafficPercent` on the InferenceService; Knative revises each pod-template change and ArgoCD owns the spec | app-level mirror (see ADR 0003) | 1 Istio gateway + Knative control plane (~500 MiB) | **chosen** |
| KServe RawDeployment | RollingUpdate only; canary needs a second InferenceService + ingress splitting | possible with Istio | lower (no Knative) | rejected: no revision-level split |
| Seldon Core v2 | Seldon `Experiment` CRDs, strong for multi-step graphs | yes, but Seldon mesh adds another control plane (and v2 needs Kafka) | high (~1.5 GiB + Kafka) | rejected for a 16 GB laptop |
| BentoML / Yatai | rollout via BentoDeployment replicas; no native traffic split | no built-in mirroring | medium | rejected: canary not first-class |
| Plain Deployment + Istio VirtualService | weight-based split, no revision object | Istio mirror | lowest | rejected: no model-lifecycle API, no revision history |

KServe gives the two things this POC is about: a **model-shaped API object**
(`InferenceService`) that Git can own, and **revision-scoped traffic weights**
that Knative already implements correctly (including the "new revision gets
`canaryTrafficPercent`, the rest stays on the previous revision" semantics).

## Consequences

- Cold start of a new revision is a real risk; `minReplicas: 1` is set on every
  InferenceService so verification does not pay the scale-from-zero penalty.
  This is a POC rule, not a production recommendation.
- Knative requires cert-manager for the KServe webhook certificates, and Istio
  for the ingress path; the compatibility matrix in `versions.env` is asserted by
  `make preflight`.
- Cluster cost: ~4.5 GiB of the 16 GiB budget with everything running.
- The predictor is a custom image rather than a built-in `sklearn` runtime,
  because the API contract is "score this customer id" (features come from Feast),
  not "score this feature vector". See ADR 0005.
