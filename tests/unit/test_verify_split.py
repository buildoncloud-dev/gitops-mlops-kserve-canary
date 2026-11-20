"""Unit tests for the traffic-split verifier used by the canary scenarios."""
from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src" / "loadgen"))

from verify_split import check_split  # noqa: E402


def test_exact_split_passes():
    result = check_split({"1": 270, "2": 30}, {"1": 90, "2": 10}, tolerance=5, min_samples=100)
    assert result["pass"] is True
    assert result["samples"] == 300


def test_split_outside_tolerance_fails():
    result = check_split({"1": 200, "2": 100}, {"1": 90, "2": 10}, tolerance=5, min_samples=100)
    assert result["pass"] is False
    assert next(c for c in result["expectations"] if c["version"] == "2")["actual_pct"] == 33.33


def test_unexpected_version_fails():
    result = check_split({"1": 290, "3": 10}, {"1": 90, "2": 10}, tolerance=5, min_samples=100)
    assert result["pass"] is False


def test_too_few_samples_fails():
    result = check_split({"1": 9, "2": 1}, {"1": 90, "2": 10}, tolerance=5, min_samples=100)
    assert result["pass"] is False


def test_tolerance_is_inclusive():
    result = check_split({"1": 85, "2": 15}, {"1": 90, "2": 10}, tolerance=5, min_samples=10)
    assert result["pass"] is True
