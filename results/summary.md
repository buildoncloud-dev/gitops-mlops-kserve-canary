# Results - 2026-11-20

Generated 2026-11-20T18:35:05+00:00 from `results/raw/*.json` by `make report`.

## Scenarios

| scenario | expected | actual | result | duration |
|---|---|---|---|---|
| baseline | InferenceService pinned to the stable version, no canary split | MODEL_VERSION=7, canaryTrafficPercent=100 | PASS | 13.0s |
| registry-aliases | MLflow model with Production and Staging aliases on distinct versions | versions=[8] Production=v7 Staging=v8 | PASS | 0.0s |
| feast-online | 50 entities: online (Redis) == offline (parquet) | {"checked":50,"mismatches":0,"p95_ms":1.405} | PASS | 18.0s |
| serving-ready | InferenceService Ready, minScale=1, 1 prediction for C000123 | ready=True url=http://churn-predictor.ml-serving.svc.cluster.local minScale=1 model=v7 http=200 body={"prediction":{"customer_id":"C000123","churn_probability":0.278489,"churn":0,"model_version":"7"},"model_version":"7"," | PASS | 1.0s |
| canary-10 | 10% v8 / 90% v7 (+/-6pp) | v8=9.0% v7=91.0% over 300 requests | PASS | 17.0s |
| canary-50 | 50% v8 / 50% v7 (+/-6pp) | v8=46.0% v7=54.0% over 300 requests | PASS | 12.0s |
| canary-100 | 100% v8 | v8=100.0% over 300 requests | PASS | 10.0s |
| shadow | >=95% of requests mirrored; label agreement >= 0.80; PSI recorded | 200 compared, agreement=0.815, psi=0.454654, p95\|dp\|=0.400263 | PASS | 9.0s |
| rollback | all traffic back on v7 after git revert | {"expectations":[{"version":"7","actual_pct":100}],"pass":true} | PASS | 16.0s |
| metrics | Prometheus returns latency p95, error ratio, agreement and per-version traffic | p95=0.090796s error_ratio=0 agreement=0.880435 (raw: results/metrics/prometheus-queries.txt) | PASS | 10.0s |
| up-noop | re-running the bring-up on a healthy stack is a no-op under 60s | rc=0, 2s | PASS | 2.0s |
| promotion-10 | InferenceService v8 at 10% canary (Git -> ArgoCD -> KServe) | git 908aa481 synced in 9s; revision ready in 1s; traffic: churn-predictor-predictor-00022=10% churn-predictor-predictor-00021=90%  | PASS | 12.0s |
| promotion-100 | InferenceService v7 at 100% canary (Git -> ArgoCD -> KServe) | git 6f6c25dc synced in 8s; revision ready in 1s; traffic: churn-predictor-predictor-00023=100%  | PASS | 11.0s |
| promotion-50 | InferenceService v8 at 50% canary (Git -> ArgoCD -> KServe) | git 53d62e72 synced in 4s; revision ready in 0s; traffic: churn-predictor-predictor-00022=50% churn-predictor-predictor-00021=50%  | PASS | 6.0s |

**14/14 passed** (0 failed, 0 skipped).

## Bring-up timing

| phase | measured | budget | flag |
|---|---|---|---|
| compose | 1s | 120s | ok |
| venv | 0s | 90s | ok |
| cluster+seed | 98s | 600s | ok |
| images | 11s | 240s | ok |
| gitops-bootstrap | 27s | 60s | ok |
| deploy | 6s | 240s | ok |

Total cold/warm `make up`: **143s** (re-run on a healthy stack: see the `up-noop` scenario).

## Model quality

| version | registry version | roc_auc | f1 | precision | recall |
|---|---|---|---|---|---|
| v1 | 7 | 0.6647 | 0.2353 | 0.4348 | 0.1613 |
| v2 | 8 | 0.7532 | 0.4375 | 0.6176 | 0.3387 |

Dataset: 1000 rows, 12 features, churn rate 0.309, sha256 `90d35a46a32723eb`.

## Feast online store

- entities checked offline vs online: **50**
- mismatches: **0** (max abs delta 0.0)
- lookup latency: mean 1.231 ms, p95 1.405 ms

## Shadow comparison

- comparisons: **200**
- label agreement: **0.815**
- mean |delta p|: 0.158599, p95 0.400263, PSI 0.454654

## Charts

![training-quality](charts/training-quality.png)

![canary-split](charts/canary-split.png)

![latency-distribution](charts/latency-distribution.png)

![shadow-drift](charts/shadow-drift.png)

![feature-lookup](charts/feature-lookup.png)


## Diagrams

- `docs/diagrams/architecture.mmd` -> `results/diagrams/architecture.png` (NOT rendered (kroki: HTTPError))

## Not verified

- Grafana dashboard PNG rendering: no `grafana-image-renderer` in the pinned image, so `results/charts/*.png` (matplotlib, from the same Prometheus/HTTP data) are the visual evidence. Dashboard JSON is in `results/dashboards/` and is provisioned into Grafana.
- Mermaid rendering unavailable for 1 diagram(s): see above.
- Everything else in `results/` comes from executed commands; see `results/logs/`.
