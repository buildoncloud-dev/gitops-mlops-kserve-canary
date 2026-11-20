# Results - 2026-11-20

Generated 2026-11-20T18:25:44+00:00 from `results/raw/*.json` by `make report`.

## Scenarios

| scenario | expected | actual | result | duration |
|---|---|---|---|---|
| baseline | InferenceService pinned to the stable version, no canary split | MODEL_VERSION=3, canaryTrafficPercent=100 | PASS | 5.0s |
| registry-aliases | MLflow model with Production and Staging aliases on distinct versions | versions=[4] Production=v3 Staging=v4 | PASS | 1.0s |
| feast-online | 50 entities: online (Redis) == offline (parquet) | {"checked":50,"mismatches":0,"p95_ms":2.743} | PASS | 16.0s |
| serving-ready | InferenceService Ready, minScale=1, 1 prediction for C000123 | ready=True url=http://churn-predictor.ml-serving.svc.cluster.local minScale=1 model=v3 http=200 body={"prediction":{"customer_id":"C000123","churn_probability":0.278489,"churn":0,"model_version":"3"},"model_version":"3"," | PASS | 1.0s |
| canary-10 | 10% v4 / 90% v3 (+/-6pp) | v4=8.33% v3=91.67% over 300 requests | PASS | 19.0s |
| canary-50 | 50% v4 / 50% v3 (+/-6pp) | v4=47.0% v3=53.0% over 300 requests | PASS | 12.0s |
| canary-100 | 100% v4 | v4=100.0% over 300 requests | PASS | 11.0s |
| shadow | >=95% of requests mirrored; label agreement >= 0.80; PSI recorded | 200 compared, agreement=0.815, psi=0.454654, p95\|dp\|=0.400263 | PASS | 12.0s |
| rollback | all traffic back on v3 after git revert | {"expectations":[{"version":"3","actual_pct":100}],"pass":true} | PASS | 17.0s |
| metrics | Prometheus returns latency p95, error ratio, agreement and per-version traffic | p95=0.091507s error_ratio=0 agreement=0.87029 (raw: results/metrics/prometheus-queries.txt) | PASS | 10.0s |
| promotion-10 | InferenceService v4 at 10% canary (Git -> ArgoCD -> KServe) | git da3faa86 synced in 9s; revision ready in 1s; traffic: churn-predictor-predictor-00019=10% churn-predictor-predictor-00018=90%  | PASS | 12.0s |
| promotion-100 | InferenceService v3 at 100% canary (Git -> ArgoCD -> KServe) | git 65ab6e5b synced in 9s; revision ready in 1s; traffic: churn-predictor-predictor-00020=100%  | PASS | 12.0s |
| promotion-50 | InferenceService v4 at 50% canary (Git -> ArgoCD -> KServe) | git 10e7d55a synced in 4s; revision ready in 0s; traffic: churn-predictor-predictor-00019=50% churn-predictor-predictor-00018=50%  | PASS | 6.0s |

**13/13 passed** (0 failed, 0 skipped).

## Bring-up timing

_No timing data yet._

## Model quality

| version | registry version | roc_auc | f1 | precision | recall |
|---|---|---|---|---|---|
| v1 | 3 | 0.6647 | 0.2353 | 0.4348 | 0.1613 |
| v2 | 4 | 0.7532 | 0.4375 | 0.6176 | 0.3387 |

Dataset: 1000 rows, 12 features, churn rate 0.309, sha256 `90d35a46a32723eb`.

## Feast online store

- entities checked offline vs online: **50**
- mismatches: **0** (max abs delta 0.0)
- lookup latency: mean 2.001 ms, p95 2.743 ms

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
