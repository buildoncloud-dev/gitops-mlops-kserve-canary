#!/usr/bin/env python3
"""Offline/online consistency check for Feast.

Reads the parquet offline source, asks the Redis online store for the same
entities and asserts the values match. Writes JSON evidence plus a CSV of
per-lookup latency so the report can chart it.
"""
from __future__ import annotations

import argparse
import csv
import json
import statistics
import sys
import time
from pathlib import Path

import pandas as pd
from feast import FeatureStore

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "src"))
from common.features import ENTITY_COLUMN, FEATURES  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True)
    parser.add_argument("--parquet", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--csv", required=True)
    parser.add_argument("--samples", type=int, default=50)
    args = parser.parse_args()

    frame = pd.read_parquet(args.parquet)
    store = FeatureStore(repo_path=args.repo)
    sample = frame.tail(args.samples).reset_index(drop=True)

    rows, latencies, mismatches = [], [], []
    for _, record in sample.iterrows():
        started = time.perf_counter()
        online = store.get_online_features(
            features=[f"churn_features:{feature}" for feature in FEATURES],
            entity_rows=[{ENTITY_COLUMN: record[ENTITY_COLUMN]}],
        ).to_dict()
        elapsed_ms = (time.perf_counter() - started) * 1000.0
        latencies.append(elapsed_ms)

        online_vector = {}
        for key, value in online.items():
            if key == ENTITY_COLUMN:
                continue
            online_vector[key.split("__")[-1]] = value[0] if isinstance(value, list) else value

        worst = 0.0
        for feature in FEATURES:
            offline_value = float(record[feature])
            online_value = online_vector.get(feature)
            if online_value is None:
                mismatches.append({"customer_id": record[ENTITY_COLUMN], "feature": feature, "reason": "missing"})
                continue
            delta = abs(float(online_value) - offline_value)
            worst = max(worst, delta)
            if delta > 1e-6:
                mismatches.append(
                    {"customer_id": record[ENTITY_COLUMN], "feature": feature,
                     "offline": offline_value, "online": float(online_value), "delta": delta}
                )
        rows.append({"customer_id": record[ENTITY_COLUMN], "lookup_ms": round(elapsed_ms, 3),
                     "max_abs_delta": round(worst, 8)})

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    summary = {
        "checked_entities": len(rows),
        "mismatches": len(mismatches),
        "max_abs_delta": round(max((r["max_abs_delta"] for r in rows), default=0.0), 8),
        "lookup_ms": {
            "mean": round(statistics.fmean(latencies), 3) if latencies else 0.0,
            "p95": round(sorted(latencies)[int(round(0.95 * (len(latencies) - 1)))], 3) if latencies else 0.0,
            "max": round(max(latencies), 3) if latencies else 0.0,
        },
        "consistent": not mismatches,
        "sample_mismatches": mismatches[:5],
        "offline_parquet": str(args.parquet),
    }
    out.write_text(json.dumps(summary, indent=2), encoding="utf-8")

    csv_path = Path(args.csv)
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    with csv_path.open("w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=["customer_id", "lookup_ms", "max_abs_delta"])
        writer.writeheader()
        writer.writerows(rows)

    print(json.dumps({k: summary[k] for k in ("checked_entities", "mismatches", "max_abs_delta", "lookup_ms", "consistent")}, indent=2))
    return 0 if summary["consistent"] else 1


if __name__ == "__main__":
    sys.exit(main())
