"""Unit tests for the feature contract and the synthetic dataset."""
from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))

from common.features import (  # noqa: E402
    ENTITY_COLUMN,
    FEATURE_BOUNDS,
    FEATURE_SETS,
    FEATURES,
    FEATURES_V1,
    FEATURES_V2,
    LABEL_COLUMN,
    TIMESTAMP_COLUMN,
    feature_matrix,
    feature_spec,
    features_for,
    out_of_bounds,
    synthetic_frame,
)


def test_dataset_is_deterministic():
    a = synthetic_frame(rows=50, seed=7)
    b = synthetic_frame(rows=50, seed=7)
    assert a.equals(b)


def test_dataset_contract():
    frame = synthetic_frame(rows=200, seed=42)
    assert len(frame) == 200
    assert list(frame.columns) == [ENTITY_COLUMN, TIMESTAMP_COLUMN, *FEATURES, LABEL_COLUMN]
    assert frame[ENTITY_COLUMN].is_unique
    assert set(frame[LABEL_COLUMN].unique()) <= {0, 1}
    # churn rate must be plausible, otherwise the demo model would be degenerate
    assert 0.15 < frame[LABEL_COLUMN].mean() < 0.45


def test_two_generations_two_feature_sets():
    assert len(FEATURES_V1) == 8
    assert len(FEATURES_V2) == 12
    assert FEATURES_V2[: len(FEATURES_V1)] == FEATURES_V1
    assert FEATURE_SETS == {"v1": FEATURES_V1, "v2": FEATURES_V2}
    assert set(FEATURES) == set(FEATURES_V2)


def test_feature_matrix_respects_generation():
    frame = synthetic_frame(rows=10, seed=1)
    assert feature_matrix(frame, "v1").shape == (10, 8)
    assert feature_matrix(frame, "v2").shape == (10, 12)
    assert feature_matrix(frame, "v2").dtype == np.float64
    assert np.allclose(feature_matrix(frame, "v2")[:, 0], frame["tenure_months"].to_numpy())


def test_feature_matrix_rejects_missing_column():
    frame = synthetic_frame(rows=5, seed=1).drop(columns=["payment_failures_90d"])
    with pytest.raises(ValueError):
        feature_matrix(frame, "v2")
    # v1 does not need the v2-only column
    assert feature_matrix(frame, "v1").shape == (5, 8)


def test_unknown_generation_is_rejected():
    with pytest.raises(ValueError):
        features_for("v3")


def test_bounds_guard():
    values = {name: (low + high) / 2 for name, (low, high) in FEATURE_BOUNDS.items()}
    assert out_of_bounds(values) == []
    values["tenure_months"] = 10_000
    assert out_of_bounds(values) == ["tenure_months"]


def test_feature_spec_matches_contract():
    spec = feature_spec("v2")
    assert spec["entity"] == ENTITY_COLUMN
    assert spec["features"] == FEATURES_V2
    assert spec["generation"] == "v2"
    assert set(spec["bounds"]) == set(FEATURES)
