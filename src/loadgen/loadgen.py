#!/usr/bin/env python3
"""HTTP load generator for the canary/shadow verification.

Runs on the host against the kind NodePort (host:30080) so the traffic takes the
exact same path as a real client: Istio ingress -> Knative -> KServe revision.

Writes one CSV row per request (the evidence file) and prints a JSON summary
that scenario scripts assert on.
"""
from __future__ import annotations

import argparse
import csv
import json
import random
import statistics
import sys
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

import requests

FIELDS = [
    "timestamp",
    "customer_id",
    "http_status",
    "latency_ms",
    "model_version",
    "revision",
    "upstream_ms",
    "error",
]


def percentile(values: list[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, int(round(pct / 100.0 * (len(ordered) - 1)))))
    return round(ordered[index], 2)


def one_request(session: requests.Session, url: str, host: str, customer_ids: list[str], timeout: float) -> dict:
    customer_id = random.choice(customer_ids)
    started = time.perf_counter()
    row = {
        "timestamp": datetime.now(timezone.utc).isoformat(timespec="milliseconds"),
        "customer_id": customer_id,
        "http_status": 0,
        "latency_ms": 0.0,
        "model_version": "",
        "revision": "",
        "upstream_ms": "",
        "error": "",
    }
    try:
        response = session.post(
            f"{url}/predict",
            json={"customer_id": customer_id},
            headers={"Host": host},
            timeout=timeout,
        )
        row["http_status"] = response.status_code
        row["latency_ms"] = round((time.perf_counter() - started) * 1000.0, 2)
        row["model_version"] = response.headers.get("X-Model-Version", "")
        row["revision"] = response.headers.get("X-Revision", "")
        row["upstream_ms"] = response.headers.get("X-Upstream-Ms", "")
        if response.status_code != 200:
            row["error"] = response.text[:180]
    except Exception as exc:  # noqa: BLE001 - recorded, never raised
        row["latency_ms"] = round((time.perf_counter() - started) * 1000.0, 2)
        row["error"] = f"{type(exc).__name__}: {exc}"[:180]
    return row


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--url", default="http://localhost:30080")
    parser.add_argument("--host", default="churn-predictor.ml-serving.example.com")
    parser.add_argument("--requests", type=int, default=300)
    parser.add_argument("--concurrency", type=int, default=8)
    parser.add_argument("--timeout", type=float, default=30.0)
    parser.add_argument("--customers", type=int, default=400, help="distinct customer ids to sample")
    parser.add_argument("--out", type=Path, required=True, help="CSV evidence path")
    parser.add_argument("--json-out", type=Path)
    parser.add_argument("--label", default="", help="scenario label recorded in the JSON summary")
    args = parser.parse_args()

    customer_ids = [f"C{i:06d}" for i in range(1, args.customers + 1)]
    random.seed(1234)

    started = time.perf_counter()
    with ThreadPoolExecutor(max_workers=args.concurrency) as pool:
        with requests.Session() as session:
            futures = [
                pool.submit(one_request, session, args.url, args.host, customer_ids, args.timeout)
                for _ in range(args.requests)
            ]
            rows = [future.result() for future in futures]
    wall_seconds = time.perf_counter() - started

    args.out.parent.mkdir(parents=True, exist_ok=True)
    with open(args.out, "w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)

    ok = [row for row in rows if row["http_status"] == 200]
    latencies = [row["latency_ms"] for row in ok]
    versions = Counter(row["model_version"] or "unknown" for row in ok)
    revisions = Counter(row["revision"] or "unknown" for row in ok)
    total = len(rows)
    summary = {
        "label": args.label,
        "url": args.url,
        "host": args.host,
        "requests": total,
        "ok": len(ok),
        "errors": total - len(ok),
        "error_rate": round((total - len(ok)) / total, 4) if total else 0.0,
        "wall_seconds": round(wall_seconds, 2),
        "rps": round(total / wall_seconds, 2) if wall_seconds else 0.0,
        "latency_ms": {
            "mean": round(statistics.fmean(latencies), 2) if latencies else 0.0,
            "p50": percentile(latencies, 50),
            "p95": percentile(latencies, 95),
            "p99": percentile(latencies, 99),
            "max": round(max(latencies), 2) if latencies else 0.0,
        },
        "by_version": dict(versions),
        "share_by_version": {k: round(v / len(ok), 4) for k, v in versions.items()} if ok else {},
        "by_revision": dict(revisions),
        "csv": str(args.out),
    }
    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps(summary, indent=2))
    return 0 if summary["error_rate"] == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
