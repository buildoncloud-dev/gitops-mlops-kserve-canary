#!/usr/bin/env python3
"""Write one scenario result file (the raw material for summary.md/json)."""
from __future__ import annotations

import argparse
import json
from datetime import datetime, timezone
from pathlib import Path

RAW = Path(__file__).resolve().parents[2] / "results" / "raw"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--expected", required=True)
    parser.add_argument("--actual", required=True)
    parser.add_argument("--status", required=True, choices=["PASS", "FAIL", "SKIP"])
    parser.add_argument("--duration", type=float, required=True)
    parser.add_argument("--started", required=True, help="ISO8601 UTC")
    parser.add_argument("--log", default="")
    parser.add_argument("--details", default="{}", help="JSON object with extra numbers")
    args = parser.parse_args()

    RAW.mkdir(parents=True, exist_ok=True)
    payload = {
        "scenario": args.name,
        "expected": args.expected,
        "actual": args.actual,
        "status": args.status,
        "started_at": args.started,
        "ended_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "duration_s": round(args.duration, 2),
        "log": args.log,
        "details": json.loads(args.details),
    }
    target = RAW / f"{args.name}.json"
    target.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    print(f"{args.status}  {args.name}  ({payload['duration_s']}s)  {args.actual}")
    return 0 if args.status == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
