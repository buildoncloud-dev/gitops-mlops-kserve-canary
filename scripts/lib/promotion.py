#!/usr/bin/env python3
"""Manifest promotion logic (pure text in / text out, so it is unit-testable).

The InferenceService is the only file CI rewrites. Formatting and comments are
preserved on purpose: reviewers read the diff of a promotion in review, so a
whole-file YAML dump would bury the two changed lines.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ALLOWED_PERCENTS = (0, 10, 50, 100)
VERSION_RE = re.compile(r'(- name: MODEL_VERSION\s*\n\s*value:\s*)"[^"]*"')
CANARY_RE = re.compile(r"(canaryTrafficPercent:\s*)(\d+)")


class PromotionError(ValueError):
    pass


def validate_percent(percent: int) -> int:
    if percent not in ALLOWED_PERCENTS:
        raise PromotionError(f"canary percent must be one of {ALLOWED_PERCENTS}, got {percent}")
    return percent


def update_manifest_text(text: str, version: str, percent: int) -> str:
    """Return the manifest with MODEL_VERSION and canaryTrafficPercent replaced."""
    if not str(version).isdigit():
        raise PromotionError(f"model version must be numeric, got {version!r}")
    validate_percent(percent)
    if not VERSION_RE.search(text):
        raise PromotionError("MODEL_VERSION env var not found in manifest")
    if not CANARY_RE.search(text):
        raise PromotionError("canaryTrafficPercent not found in manifest")
    updated = VERSION_RE.sub(lambda m: f'{m.group(1)}"{version}"', text, count=1)
    updated = CANARY_RE.sub(lambda m: f"{m.group(1)}{percent}", updated, count=1)
    return updated


def read_manifest_values(text: str) -> dict:
    version = VERSION_RE.search(text)
    percent = CANARY_RE.search(text)
    return {
        "model_version": version.group(0).split('"')[1] if version else None,
        "canary_percent": int(percent.group(2)) if percent else None,
    }


def expected_share(percent: int) -> dict:
    """Canary share for the new revision and the stable share for the old one."""
    validate_percent(percent)
    return {"canary": percent, "stable": 100 - percent}


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)

    set_cmd = sub.add_parser("set", help="rewrite MODEL_VERSION / canaryTrafficPercent")
    set_cmd.add_argument("--manifest", type=Path, required=True)
    set_cmd.add_argument("--version", required=True)
    set_cmd.add_argument("--percent", type=int, required=True)
    set_cmd.add_argument("--dry-run", action="store_true")

    show = sub.add_parser("show", help="print the current values")
    show.add_argument("--manifest", type=Path, required=True)

    args = parser.parse_args()
    text = args.manifest.read_text(encoding="utf-8")

    if args.command == "show":
        print(json.dumps(read_manifest_values(text)))
        return 0

    updated = update_manifest_text(text, args.version, args.percent)
    if args.dry_run:
        print(updated)
        return 0
    args.manifest.write_text(updated, encoding="utf-8")
    print(json.dumps({"manifest": str(args.manifest), **read_manifest_values(updated)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
