"""Front door used by the demo: canary routing + shadow mirroring + metrics.

Routing to the KServe InferenceService goes through the Istio ingress gateway
with the Knative/KServe host header, so Knative's traffic split (set by
`canaryTrafficPercent` in Git) is what decides v1 vs v2.

Shadow traffic: every request is *also* sent to `churn-shadow` (the challenger
deployed as a plain Deployment). The comparison is recorded per request, so
"agreement" and the probability delta are measured on identical inputs.
"""
from __future__ import annotations

import asyncio
import json
import logging
import os
import statistics
import threading
import time
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

import requests
from fastapi import FastAPI, HTTPException, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest

from common.drift import probability_delta, population_stability_index

LOG = logging.getLogger("router")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

PRIMARY_URL = os.environ.get("PRIMARY_URL", "http://istio-ingressgateway.istio-system.svc.cluster.local")
PRIMARY_HOST = os.environ.get("PRIMARY_HOST", "churn-predictor.ml-serving.example.com")
SHADOW_URL = os.environ.get("SHADOW_URL", "http://churn-shadow.ml-serving.svc.cluster.local:8080")
MIRROR_ENABLED = os.environ.get("MIRROR_ENABLED", "true").lower() == "true"
SHADOW_LOG = Path(os.environ.get("SHADOW_LOG", "/var/log/shadow/shadow.jsonl"))
WINDOW = int(os.environ.get("SHADOW_WINDOW", "200"))
TIMEOUT = float(os.environ.get("UPSTREAM_TIMEOUT", "20"))

REQUESTS = Counter("router_requests_total", "Requests handled", ["model_version", "outcome"])
LATENCY = Histogram(
    "router_request_duration_seconds",
    "End-to-end latency through the gateway",
    ["model_version"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0),
)
MIRRORED = Counter("router_shadow_requests_total", "Requests mirrored to the challenger", ["outcome"])
UPSTREAM_ERRORS = Counter("router_upstream_errors_total", "Upstream failures", ["target", "kind"])
AGREEMENT = Gauge("router_shadow_agreement_ratio", "Label agreement over the sliding window")
DELTA = Histogram(
    "router_shadow_probability_delta",
    "|p_primary - p_shadow| per request",
    buckets=(0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0),
)
PSI = Gauge("router_shadow_psi", "PSI of shadow vs primary probabilities (sliding window)")

_lock = threading.Lock()
_window: deque = deque(maxlen=WINDOW)
_pool = ThreadPoolExecutor(max_workers=8, thread_name_prefix="mirror")
_totals = {"mirrored": 0, "failed": 0, "agree": 0, "compared": 0}
_primary_probs: deque = deque(maxlen=WINDOW)
_shadow_probs: deque = deque(maxlen=WINDOW)


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds")


def _post(url: str, customer_id: str, host: str | None = None) -> tuple[requests.Response, float]:
    headers = {"Content-Type": "application/json"}
    if host:
        headers["Host"] = host
    started = time.perf_counter()
    response = requests.post(
        f"{url}/v1/models/churn:predict",
        json={"instances": [{"customer_id": customer_id}]},
        headers=headers,
        timeout=TIMEOUT,
    )
    return response, (time.perf_counter() - started) * 1000.0


def _record(entry: dict) -> None:
    """Persist one comparison and refresh the sliding-window gauges."""
    SHADOW_LOG.parent.mkdir(parents=True, exist_ok=True)
    with _lock:
        _window.append(entry)
        _primary_probs.append(entry["primary_probability"])
        _shadow_probs.append(entry["shadow_probability"])
        _totals["mirrored"] += 1
        _totals["compared"] += 1
        if entry["agree"]:
            _totals["agree"] += 1
        agreement = _totals["agree"] / _totals["compared"]
    with open(SHADOW_LOG, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(entry) + "\n")
    AGREEMENT.set(agreement)
    PSI.set(population_stability_index(list(_primary_probs), list(_shadow_probs)))
    DELTA.observe(entry["abs_delta"])


def _mirror(customer_id: str, primary_version: str, primary_probability: float) -> None:
    try:
        response, _ = _post(SHADOW_URL, customer_id)
        if response.status_code != 200:
            UPSTREAM_ERRORS.labels(target="shadow", kind=str(response.status_code)).inc()
            with _lock:
                _totals["failed"] += 1
            MIRRORED.labels(outcome="error").inc()
            return
        body = response.json()["predictions"][0]
        shadow_probability = float(body["churn_probability"])
        entry = {
            "ts": _now(),
            "customer_id": customer_id,
            "primary_version": primary_version,
            "shadow_version": str(body.get("model_version", "unknown")),
            "primary_probability": round(primary_probability, 6),
            "shadow_probability": round(shadow_probability, 6),
            "abs_delta": round(probability_delta(primary_probability, shadow_probability), 6),
            "primary_label": int(primary_probability >= 0.5),
            "shadow_label": int(shadow_probability >= 0.5),
            "agree": int(primary_probability >= 0.5) == int(shadow_probability >= 0.5),
        }
        _record(entry)
        MIRRORED.labels(outcome="ok").inc()
    except Exception as exc:  # noqa: BLE001 - mirroring must never break serving
        LOG.warning("shadow mirror failed: %s", exc)
        UPSTREAM_ERRORS.labels(target="shadow", kind=type(exc).__name__).inc()
        with _lock:
            _totals["failed"] += 1
        MIRRORED.labels(outcome="error").inc()


app = FastAPI(title="churn-router")


@app.get("/healthz")
def healthz() -> dict:
    return {
        "status": "ok",
        "primary": PRIMARY_URL,
        "primary_host": PRIMARY_HOST,
        "shadow": SHADOW_URL,
        "mirror_enabled": MIRROR_ENABLED,
    }


@app.post("/predict")
async def predict(request: Request, response: Response) -> dict:
    body = await request.json()
    customer_id = body.get("customer_id") if isinstance(body, dict) else None
    if not customer_id:
        raise HTTPException(status_code=422, detail="expected {'customer_id': '...'}")

    try:
        upstream, elapsed_ms = await asyncio.to_thread(_post, PRIMARY_URL, customer_id, PRIMARY_HOST)
    except Exception as exc:  # noqa: BLE001
        UPSTREAM_ERRORS.labels(target="primary", kind=type(exc).__name__).inc()
        REQUESTS.labels(model_version="none", outcome="error").inc()
        raise HTTPException(status_code=502, detail=f"primary request failed: {type(exc).__name__}") from exc

    if upstream.status_code != 200:
        UPSTREAM_ERRORS.labels(target="primary", kind=str(upstream.status_code)).inc()
        REQUESTS.labels(model_version="none", outcome=str(upstream.status_code)).inc()
        raise HTTPException(status_code=502, detail=f"primary returned {upstream.status_code}")

    prediction = upstream.json()["predictions"][0]
    version = str(upstream.headers.get("X-Model-Version", prediction.get("model_version", "unknown")))
    REQUESTS.labels(model_version=version, outcome="ok").inc()
    LATENCY.labels(model_version=version).observe(elapsed_ms / 1000.0)

    if MIRROR_ENABLED:
        _pool.submit(_mirror, customer_id, version, float(prediction["churn_probability"]))

    response.headers["X-Model-Version"] = version
    response.headers["X-Revision"] = upstream.headers.get("X-Revision", "")
    response.headers["X-Upstream-Ms"] = f"{elapsed_ms:.1f}"
    return {"prediction": prediction, "model_version": version, "latency_ms": round(elapsed_ms, 2)}


@app.get("/shadow/summary")
def shadow_summary() -> dict:
    with _lock:
        entries = list(_window)
        totals = dict(_totals)
        window_agree = sum(1 for entry in entries if entry["agree"])
    if not entries:
        return {"comparisons": 0, "note": "no shadow comparisons yet"}
    deltas = sorted(entry["abs_delta"] for entry in entries)
    return {
        "window_size": len(entries),
        "window_limit": WINDOW,
        "totals": totals,
        "agreement": round(window_agree / len(entries), 4),
        "agreement_cumulative": round(totals["agree"] / totals["compared"], 4) if totals["compared"] else None,
        "mean_abs_delta": round(statistics.fmean(deltas), 6),
        "p95_abs_delta": deltas[min(len(deltas) - 1, int(round(0.95 * (len(deltas) - 1))))],
        "max_abs_delta": deltas[-1],
        "psi": population_stability_index(list(_primary_probs), list(_shadow_probs)),
        "primary_versions": sorted({entry["primary_version"] for entry in entries}),
        "shadow_versions": sorted({entry["shadow_version"] for entry in entries}),
        "last": entries[-1],
    }


@app.get("/metrics")
def metrics() -> Response:
    return Response(content=generate_latest(), media_type=CONTENT_TYPE_LATEST)
