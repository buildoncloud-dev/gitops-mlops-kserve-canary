"""Pure functions for the shadow comparison / drift story.

Kept dependency-free (stdlib + math) so the unit tests are fast and the same
code can be imported by the router image without pulling pandas.
"""
from __future__ import annotations

import math
from collections import Counter
from typing import Iterable, Sequence


def label_agreement(pairs: Iterable[tuple[int, int]]) -> float:
    """Share of requests where primary and shadow agree on the label."""
    total = 0
    same = 0
    for primary, shadow in pairs:
        total += 1
        if int(primary) == int(shadow):
            same += 1
    return 1.0 if total == 0 else same / total


def probability_delta(primary: float, shadow: float) -> float:
    return abs(float(primary) - float(shadow))


def population_stability_index(
    reference: Sequence[float], current: Sequence[float], bins: int = 10
) -> float:
    """PSI of the shadow distribution against the primary (reference) one.

    PSI < 0.1   -> no meaningful shift
    0.1 .. 0.25 -> moderate shift (watch)
    > 0.25      -> significant shift (alert)

    Bins are **deciles of the reference distribution**, which is what makes PSI
    comparable across runs with different sample sizes. Fixed-width bins over
    [0, 1] look alarming for a concentrated score distribution: a 2-point shift
    can move half the mass across a boundary and produce a PSI of 0.6 for what is
    not a real drift.
    """
    if not reference or not current:
        return 0.0
    edges = _quantile_edges(reference, bins)
    ref_counts = Counter(_bucket_index(value, edges) for value in reference)
    cur_counts = Counter(_bucket_index(value, edges) for value in current)
    ref_total, cur_total = len(reference), len(current)

    psi = 0.0
    for index in range(len(edges) - 1):
        ref_share = ref_counts.get(index, 0) / ref_total
        cur_share = cur_counts.get(index, 0) / cur_total
        # Smoothing keeps empty bins from producing infinities on small samples.
        ref_share = max(ref_share, 1e-4)
        cur_share = max(cur_share, 1e-4)
        psi += (cur_share - ref_share) * math.log(cur_share / ref_share)
    return round(psi, 6)


def _quantile_edges(reference: Sequence[float], bins: int) -> list[float]:
    ordered = sorted(float(value) for value in reference)
    size = len(ordered)
    cuts = sorted({
        ordered[min(size - 1, max(0, int(round(index * size / bins))))]
        for index in range(1, bins)
    })
    if len(cuts) < 2:
        # Degenerate reference (all values identical): fall back to fixed width.
        return [i / bins for i in range(bins + 1)]
    return [float("-inf"), *cuts, float("inf")]


def _bucket_index(value: float, edges: Sequence[float]) -> int:
    for index in range(len(edges) - 1):
        if edges[index] <= value < edges[index + 1]:
            return index
    return len(edges) - 2


def summarize(
    primary_probs: Sequence[float],
    shadow_probs: Sequence[float],
    primary_labels: Sequence[int],
    shadow_labels: Sequence[int],
) -> dict:
    """Aggregate the numbers the dashboard and summary.json report."""
    pairs = list(zip(primary_labels, shadow_labels))
    deltas = [probability_delta(a, b) for a, b in zip(primary_probs, shadow_probs)]
    deltas_sorted = sorted(deltas)
    p95_index = min(len(deltas_sorted) - 1, int(round(0.95 * (len(deltas_sorted) - 1)))) if deltas else 0
    return {
        "requests": len(pairs),
        "agreement": round(label_agreement(pairs), 4),
        "mean_abs_probability_delta": round(sum(deltas) / len(deltas), 6) if deltas else 0.0,
        "p95_abs_probability_delta": round(deltas_sorted[p95_index], 6) if deltas else 0.0,
        "max_abs_probability_delta": round(max(deltas), 6) if deltas else 0.0,
        "psi": population_stability_index(primary_probs, shadow_probs),
    }
