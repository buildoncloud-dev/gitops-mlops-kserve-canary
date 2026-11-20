#!/usr/bin/env python3
"""Parse `promtool query instant` text output into the four SLI numbers.

promtool prints one sample per line, e.g.:
  {model_version="3"} 0.014285714285714285 @[1795197736.682]
  {} 12 @[1795197736.682]
An empty vector prints "no data" (older versions print nothing).
"""
from __future__ import annotations

import json
import re
import sys

SAMPLE = re.compile(r"([-+0-9.eE]+)\s*@")


def values(path: str) -> list[list[float]]:
    """Return one list of sample values per query block."""
    blocks: list[list[float]] = []
    current: list[float] | None = None
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            if line.startswith("### "):
                current = []
                blocks.append(current)
                continue
            if current is None:
                continue
            match = SAMPLE.search(line.strip())
            if match:
                current.append(float(match.group(1)))
    return blocks


def main() -> int:
    blocks = values(sys.argv[1])
    blocks += [[]] * (5 - len(blocks))
    latency, error_ratio, agreement, traffic, shadow = blocks[:5]
    result = {
        "latency_p95": round(max(latency), 6) if latency else None,
        "error_ratio": round(max(error_ratio), 6) if error_ratio else 0.0,
        "agreement": round(max(agreement), 6) if agreement else None,
        "traffic_samples": len(traffic),
        "traffic_values": [round(value, 3) for value in traffic],
        "shadow_requests": round(sum(shadow), 3) if shadow else None,
        "queries": len(blocks),
    }
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
