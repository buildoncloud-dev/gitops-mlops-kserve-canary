"""Feast online-store service: entity ID -> feature vector.

Separating this from the predictor keeps the serving image small (no Feast /
Redis client) and makes the online-store latency measurable on its own. In
production this is the same role a Feast feature server plays.
"""
from __future__ import annotations

import logging
import os
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException, Response
from feast import FeatureStore
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

LOG = logging.getLogger("feature-service")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

REPO_PATH = os.environ.get("FEAST_REPO_PATH", "/app/feature_repo")
FEATURE_VIEW = os.environ.get("FEAST_FEATURE_VIEW", "churn_features")
ENTITY = "customer_id"

REQUESTS = Counter("feature_service_requests_total", "Lookups", ["outcome"])
LATENCY = Histogram(
    "feature_service_lookup_seconds",
    "Redis online-store lookup latency",
    buckets=(0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5),
)

state: dict = {"store": None, "features": [], "ready": False}


def _flatten(payload: dict) -> dict:
    """Feast may key results as 'view__feature'; normalise to bare feature names."""
    features = {}
    for key, value in payload.items():
        if key == ENTITY:
            continue
        name = key.split("__")[-1]
        features[name] = (value[0] if isinstance(value, list) and value else value)
    return features


@asynccontextmanager
async def lifespan(_: FastAPI):
    store = FeatureStore(repo_path=REPO_PATH)
    view = store.get_feature_view(FEATURE_VIEW)
    state["features"] = [f"{FEATURE_VIEW}:{feature.name}" for feature in view.features]
    state["store"] = store
    state["ready"] = True
    LOG.info("feast ready: %d features from view %s", len(state["features"]), FEATURE_VIEW)
    yield


app = FastAPI(title="churn-feature-service", lifespan=lifespan)


@app.get("/healthz")
def healthz() -> dict:
    if not state["ready"]:
        raise HTTPException(status_code=503, detail="feast not initialised")
    return {"status": "ok", "feature_view": FEATURE_VIEW, "feature_count": len(state["features"])}


@app.get("/features/{customer_id}")
def features(customer_id: str) -> dict:
    started = time.perf_counter()
    try:
        payload = state["store"].get_online_features(
            features=state["features"], entity_rows=[{ENTITY: customer_id}]
        ).to_dict()
    except Exception as exc:  # noqa: BLE001 - surface Redis/registry problems as 503
        REQUESTS.labels(outcome="error").inc()
        LOG.exception("online lookup failed")
        raise HTTPException(status_code=503, detail=f"online store error: {type(exc).__name__}") from exc

    LATENCY.observe(time.perf_counter() - started)
    vector = _flatten(payload)
    if not vector or all(value is None for value in vector.values()):
        REQUESTS.labels(outcome="miss").inc()
        raise HTTPException(status_code=404, detail=f"no online features for {customer_id}")
    REQUESTS.labels(outcome="hit").inc()
    return {"customer_id": customer_id, "features": vector}


@app.get("/metrics")
def metrics() -> Response:
    return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)
