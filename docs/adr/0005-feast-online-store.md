# ADR 0005 - Feast for features, with the registry baked into the image

- **Status:** accepted
- **Date:** 2026-11-20

## Context

Training and serving must read the *same* feature definitions, and the serving
path must fetch features by entity id (`customer_id`) rather than trusting the
caller to send a vector. The online store has to answer in single-digit
milliseconds, because it sits inside every prediction's latency budget.

## Decision

- **Feast 0.40.0**, offline store = the parquet file written by
  `src/train/train.py`, online store = Redis 7.4.
- One entity (`customer`), one feature view (`churn_features`, TTL 365 days), 8
  float features. `src/common/features.py` is the single definition; the Feast
  repo imports `FEATURES` from it and training asserts the same order.
- Materialisation: `feast materialize 2026-08-01 2026-11-21`, i.e. 1,000 rows, run
  once by `make seed` (~2 s).
- The **registry (`registry.db`) is baked into the feature-service image** at
  build time; the in-cluster copy of `feature_store.yaml` points Redis at
  `redis.model-registry.svc.cluster.local:6379`.

## Why the registry is baked in

A remote registry (S3/GCS) would be the production answer. Here it would add a
second S3 client, credentials and a failure mode to a service whose job is to be
boring. Baking it makes the feature-service image a **pure function of the
feature repo**: same repo state -> same image digest. The consequence is that a
feature-definition change requires an image rebuild, which `make seed && make
images` already does.

## Consequences

- `make seed` must run before `make images` (the Docker build fails loudly if
  `registry.db` is missing: `test -s /app/feature_repo/registry.db`).
- The API returns a *features* map, not a vector; the predictor orders it by
  `feature_spec.json` (written at training time) and rejects a vector of the wrong
  width. A silent feature reorder is therefore a 500 at start-up, not a wrong
  prediction in production.
- Redis is configured with `maxmemory 256mb` + `allkeys-lru`: eviction looks like
  a feature miss (404) rather than a stale value. The router surfaces that as an
  error, and `feature_service_requests_total{outcome="miss"}` counts it.
- No feature server (Feast's own `feast serve`) is used; a ~60-line FastAPI wrapper
  keeps the latency observable and the image small (~500 MB vs ~1.2 GB).
