"""Unit tests for the shadow comparison / drift maths."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))

from common.drift import label_agreement, population_stability_index, probability_delta, summarize  # noqa: E402


def test_label_agreement_counts_pairs():
    assert label_agreement([(1, 1), (0, 1), (1, 1), (0, 0)]) == 0.75
    assert label_agreement([]) == 1.0


def test_probability_delta_is_absolute():
    assert probability_delta(0.2, 0.55) == pytest.approx(0.35, abs=1e-9)


def test_psi_identical_distributions_is_zero():
    values = [i / 100 for i in range(100)]
    assert population_stability_index(values, values) == 0.0


def test_psi_detects_a_large_shift():
    reference = [(i + 0.5) / 500 for i in range(500)]
    shifted = [0.85 + (i % 10) * 0.001 for i in range(500)]
    assert population_stability_index(reference, shifted) > 0.25


def test_psi_small_shift_stays_low():
    # A 3% rescale of a uniform score distribution is a genuinely small shift.
    reference = [(i + 0.5) / 500 for i in range(500)]
    similar = [min(0.999, value * 0.97 + 0.01) for value in reference]
    assert population_stability_index(reference, similar) < 0.1


def test_summarize_reports_the_expected_shape():
    result = summarize(
        primary_probs=[0.9, 0.1, 0.8, 0.2],
        shadow_probs=[0.88, 0.12, 0.7, 0.3],
        primary_labels=[1, 0, 1, 0],
        shadow_labels=[1, 0, 1, 0],
    )
    assert result["requests"] == 4
    assert result["agreement"] == 1.0
    assert 0.0 < result["mean_abs_probability_delta"] <= 0.1
    assert result["max_abs_probability_delta"] == pytest.approx(0.1, abs=1e-6)
    assert result["psi"] >= 0.0
    assert set(result) == {
        "requests", "agreement", "mean_abs_probability_delta",
        "p95_abs_probability_delta", "max_abs_probability_delta", "psi",
    }
