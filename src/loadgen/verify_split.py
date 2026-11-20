#!/usr/bin/env python3
"""Assert a traffic split from a loadgen CSV (canary verification).

Example:
    verify_split.py traffic.csv --expect 1:10 --expect 2:90 --tolerance 5
"""
from __future__ import annotations

import argparse
import csv
import json
import sys
from collections import Counter


def check_split(counts: dict[str, int], expected: dict[str, float], tolerance: float,
                min_samples: int) -> dict:
    """Pure check used by both the CLI and the unit tests."""
    total = sum(counts.values())
    passed = total >= min_samples and abs(sum(expected.values()) - 100.0) < 0.001
    checks = []
    for version, want in expected.items():
        got = 100.0 * counts.get(version, 0) / total if total else 0.0
        ok_check = abs(got - want) <= tolerance
        checks.append({"version": version, "expected_pct": want, "actual_pct": round(got, 2),
                       "count": counts.get(version, 0), "pass": ok_check})
        passed = passed and ok_check

    unknown = {v for v in counts if v not in expected}
    if unknown:
        unknown_count = sum(counts[v] for v in unknown)
        checks.append({"version": ",".join(sorted(unknown)), "expected_pct": 0.0,
                       "actual_pct": round(100.0 * unknown_count / total, 2) if total else 0.0,
                       "count": unknown_count, "pass": False})
        passed = False
    return {"samples": total, "tolerance_pp": tolerance, "expectations": checks, "pass": bool(passed)}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("csv_path")
    parser.add_argument("--expect", action="append", required=True, metavar="VERSION:PERCENT")
    parser.add_argument("--tolerance", type=float, default=5.0, help="absolute percentage points")
    parser.add_argument("--min-samples", type=int, default=50)
    args = parser.parse_args()

    with open(args.csv_path, newline="", encoding="utf-8") as handle:
        rows = list(csv.DictReader(handle))
    ok = [row for row in rows if row["http_status"] == "200"]
    counts = Counter(row["model_version"] for row in ok)
    expected = {}
    for item in args.expect:
        version, percent = item.split(":")
        expected[version] = float(percent)

    result = check_split(counts, expected, args.tolerance, args.min_samples)
    result["csv"] = args.csv_path
    print(json.dumps(result, indent=2))
    return 0 if result["pass"] else 1


if __name__ == "__main__":
    sys.exit(main())
