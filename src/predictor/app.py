"""Custom KServe predictor: entity ID in, churn probability out.

Why a custom predictor instead of the built-in sklearn runtime:
the API contract is "score this customer", not "score this feature vector".
The pod fetches the feature vector from the Feast online store (Redis) by
``customer_id`` and only then calls the model. That is the same code path in
every revision, so canary and shadow compare like with like.

Model resolution (all through the MLflow REST API, no mlflow SDK in the image):
  MODEL_VERSION=<n>            -> pinned version written by the GitOps promotion
  MODEL_VERSION="alias:Staging" -> resolve the alias at start-up (rollback path)
"""
from __future__ import annotations

import json
import logging
import os
import time
from contextlib import asynccontextmanager
from pathlib import Path

import joblib
import numpy as np
import requests
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

LOG = logging.getLogger("predictor")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

MLFLOW_URL = os.environ.get("MLFLOW_TRACKING_URI", "http://mlflow.model-registry.svc.cluster.local:5000")
MLFLOW_PUBLIC_URL = os.environ.get("MLFLOW_PUBLIC_URL", MLFLOW_URL)
MODEL_NAME = os.environ.get("MODEL_NAME", "churn-classifier")
MODEL_VERSION_SPEC = os.environ.get("MODEL_VERSION", "alias:Production")
FEATURE_SERVICE_URL = os.environ.get("FEATURE_SERVICE_URL", "http://churn-feature-service.ml-serving.svc.cluster.local:8080")
REVISION = os.environ.get("K_REVISION", "local")
MODEL_DIR = Path(os.environ.get("MODEL_DIR", "/tmp/model"))

PREDICTIONS = Counter("predictor_predictions_total", "Predictions served", ["model_version", "outcome"])
LATENCY = Histogram(
    "predictor_request_seconds",
    "End-to-end predictor latency",
    ["model_version"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
)
FEATURE_ERRORS = Counter("predictor_feature_errors_total", "Feature lookups that failed", ["reason"])

state: dict = {"ready": False, "model": None, "version": None, "alias": None, "features": [], "loaded_at": None}


def resolve_version() -> tuple[str, str | None]:
    """Return (version, alias) from MODEL_VERSION, querying MLflow for aliases."""
    spec = MODEL_VERSION_SPEC.strip()
    if spec.startswith("alias:"):
        alias = spec.split(":", 1)[1]
        response = requests.get(
            f"{MLFLOW_URL}/api/2.0/mlflow/registered-models/alias",
            params={"name": MODEL_NAME, "alias": alias},
            timeout=10,
        )
        response.raise_for_status()
        return str(response.json()["model_version"]["version"]), alias
    return spec, None


def download_artifact(version: str, name: str) -> Path:
    detail = requests.get(
        f"{MLFLOW_URL}/api/2.0/mlflow/model-versions/get",
        params={"name": MODEL_NAME, "version": version},
        timeout=10,
    )
    detail.raise_for_status()
    run_id = detail.json()["model_version"]["run_id"]
    target = MODEL_DIR / name
    target.parent.mkdir(parents=True, exist_ok=True)
    with requests.get(
        f"{MLFLOW_URL}/get-artifact", params={"path": f"model/{name}", "run_id": run_id},
        timeout=60, stream=True,
    ) as response:
        response.raise_for_status()
        with open(target, "wb") as handle:
            for chunk in response.iter_content(chunk_size=1 << 16):
                handle.write(chunk)
    return target


def load_model() -> None:
    MODEL_DIR.mkdir(parents=True, exist_ok=True)
    version, alias = resolve_version()
    deadline = time.time() + 120
    while True:
        try:
            download_artifact(version, "model.pkl")
            download_artifact(version, "feature_spec.json")
            break
        except Exception as exc:  # noqa: BLE001 - retry until the deadline
            if time.time() > deadline:
                raise
            LOG.warning("artifact download failed (%s), retrying in 3s", exc)
            time.sleep(3)

    spec = json.loads((MODEL_DIR / "feature_spec.json").read_text(encoding="utf-8"))
    state["model"] = joblib.load(MODEL_DIR / "model.pkl")
    state["version"] = version
    state["alias"] = alias
    state["features"] = spec["features"]
    state["loaded_at"] = time.time()
    state["ready"] = True
    LOG.info("model ready: %s v%s (alias=%s) revision=%s features=%d",
             MODEL_NAME, version, alias, REVISION, len(state["features"]))


@asynccontextmanager
async def lifespan(_: FastAPI):
    load_model()
    yield


app = FastAPI(title="churn-predictor", lifespan=lifespan)


def fetch_features(customer_id: str) -> dict:
    response = requests.get(f"{FEATURE_SERVICE_URL}/features/{customer_id}", timeout=5)
    if response.status_code == 404:
        FEATURE_ERRORS.labels(reason="missing").inc()
        raise HTTPException(status_code=404, detail=f"no features for customer {customer_id}")
    if response.status_code != 200:
        FEATURE_ERRORS.labels(reason="upstream").inc()
        raise HTTPException(status_code=503, detail="feature service unavailable")
    return response.json()["features"]


@app.get("/healthz")
def healthz() -> dict:
    if not state["ready"]:
        raise HTTPException(status_code=503, detail="model not loaded")
    return {
        "status": "ok",
        "model": MODEL_NAME,
        "model_version": state["version"],
        "alias": state["alias"],
        "revision": REVISION,
    }


@app.get("/v1/models/churn")
def model_info() -> dict:
    if not state["ready"]:
        raise HTTPException(status_code=503, detail="model not loaded")
    return {
        "model": MODEL_NAME,
        "model_version": state["version"],
        "alias": state["alias"],
        "revision": REVISION,
        "features": state["features"],
        "loaded_at": state["loaded_at"],
    }


@app.post("/v1/models/churn:predict")
async def predict(request: Request, response: Response) -> dict:
    if not state["ready"]:
        raise HTTPException(status_code=503, detail="model not loaded")

    started = time.perf_counter()
    body = await request.json()
    instances = body.get("instances") if isinstance(body, dict) else None
    if instances is None and isinstance(body, dict) and "customer_id" in body:
        instances = [body]
    if not isinstance(instances, list) or not instances:
        raise HTTPException(status_code=422, detail="expected {'instances': [{'customer_id': '...'}]}")

    predictions = []
    for instance in instances:
        customer_id = (instance or {}).get("customer_id")
        if not customer_id:
            raise HTTPException(status_code=422, detail="each instance needs a customer_id")
        features = fetch_features(customer_id)
        vector = np.array([[float(features[name]) for name in state["features"]]], dtype="float64")
        probability = float(state["model"].predict_proba(vector)[0][1])
        predictions.append(
            {
                "customer_id": customer_id,
                "churn_probability": round(probability, 6),
                "churn": int(probability >= 0.5),
                "model_version": state["version"],
            }
        )

    elapsed = time.perf_counter() - started
    LATENCY.labels(model_version=str(state["version"])).observe(elapsed)
    PREDICTIONS.labels(model_version=str(state["version"]), outcome="ok").inc(len(predictions))
    response.headers["X-Model-Version"] = str(state["version"])
    response.headers["X-Revision"] = REVISION
    return {"predictions": predictions}


@app.get("/metrics")
def metrics() -> Response:
    return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)
