"""Single definition of the churn feature contract.

Training, the Feast feature view and the predictor all read this module so a
feature renamed in one place cannot silently diverge from the others. The
ordering inside each feature set is part of the contract: it is written into
``feature_spec.json`` at training time and validated by the predictor at start-up.

Two model generations, two feature sets (both served by the same Feast view):

* v1 - the 8 behavioural features that have been live since day one
* v2 - the same 8 plus 4 payment/engagement features added by the challenger

That is the realistic reason a challenger wins: it sees more signal, not a
different algorithm on the same data.
"""
from __future__ import annotations

from datetime import datetime, timezone

import numpy as np
import pandas as pd

ENTITY_COLUMN = "customer_id"
LABEL_COLUMN = "churn"
TIMESTAMP_COLUMN = "event_timestamp"

FEATURES_V1: list[str] = [
    "tenure_months",
    "monthly_charges",
    "total_charges",
    "num_support_tickets",
    "avg_monthly_usage_gb",
    "contract_type",
    "payment_method_risk",
    "days_since_last_login",
]

FEATURES_V2: list[str] = FEATURES_V1 + [
    "payment_failures_90d",
    "avg_days_between_logins",
    "discount_pct",
    "support_ticket_growth",
]

# Everything Feast has to serve; a superset of both model generations.
FEATURES: list[str] = FEATURES_V2
FEATURE_SETS: dict[str, list[str]] = {"v1": FEATURES_V1, "v2": FEATURES_V2}

# Ranges used for sanity checks in serving (cheap guard against bad online data).
FEATURE_BOUNDS: dict[str, tuple[float, float]] = {
    "tenure_months": (0.0, 120.0),
    "monthly_charges": (0.0, 500.0),
    "total_charges": (0.0, 60_000.0),
    "num_support_tickets": (0.0, 50.0),
    "avg_monthly_usage_gb": (0.0, 2_000.0),
    "contract_type": (0.0, 2.0),
    "payment_method_risk": (0.0, 1.0),
    "days_since_last_login": (0.0, 365.0),
    "payment_failures_90d": (0.0, 10.0),
    "avg_days_between_logins": (0.0, 60.0),
    "discount_pct": (0.0, 100.0),
    "support_ticket_growth": (-5.0, 10.0),
}


def synthetic_frame(rows: int = 1000, seed: int = 42) -> pd.DataFrame:
    """Deterministic, small churn dataset (~140 KB parquet, 12 features).

    Deliberately tiny: the POC proves the platform path, not model quality. The
    label depends on the v2-only features (payment failures, engagement) which is
    why v2 is a genuine improvement rather than a coin flip.
    """
    rng = np.random.default_rng(seed)
    tenure = rng.integers(0, 72, rows).astype(float)
    monthly = np.round(rng.gamma(4.0, 18.0, rows) + 20.0, 2)
    total = np.round(monthly * np.maximum(tenure, 1.0) * rng.uniform(0.85, 1.05, rows), 2)
    tickets = rng.poisson(1.4, rows).astype(float)
    usage = np.round(rng.gamma(2.5, 22.0, rows), 2)
    contract = rng.integers(0, 3, rows).astype(float)  # 0=monthly, 1=annual, 2=two-year
    payment_risk = np.round(rng.beta(2.0, 5.0, rows), 4)
    last_login = rng.gamma(2.0, 12.0, rows) + rng.integers(0, 30, rows)

    payment_failures = rng.poisson(0.55, rows).astype(float)
    login_gap = np.round(rng.gamma(2.2, 5.5, rows) + 1.0, 2)
    discount = np.round(np.clip(rng.normal(8.0, 12.0, rows), 0.0, 45.0), 2)
    ticket_growth = np.round(rng.normal(0.0, 1.6, rows), 2)

    # Churn propensity: v1 signal (tenure, price, tickets, risk) plus the v2-only
    # signal (failed payments, disengagement, discount, ticket trend).
    z = (
        -3.35
        - 0.035 * tenure
        + 0.010 * monthly
        + 0.40 * tickets
        + 1.05 * payment_risk
        + 0.85 * (contract == 0)
        + 0.010 * last_login
        - 0.004 * usage
        + 0.62 * payment_failures
        + 0.085 * login_gap
        - 0.028 * discount
        + 0.30 * ticket_growth
        + rng.normal(0.0, 0.45, rows)
    )
    prob = 1.0 / (1.0 + np.exp(-z))
    label = (rng.uniform(0.0, 1.0, rows) < prob).astype(int)

    now = datetime(2026, 11, 20, tzinfo=timezone.utc)
    # Spread events over the last 90 days so Feast TTL/materialisation is meaningful.
    offsets = rng.integers(0, 90 * 24 * 3600, rows)
    timestamps = [now - pd.Timedelta(seconds=int(s)) for s in offsets]

    frame = pd.DataFrame(
        {
            ENTITY_COLUMN: [f"C{i:06d}" for i in range(1, rows + 1)],
            TIMESTAMP_COLUMN: pd.to_datetime(timestamps, utc=True),
            "tenure_months": tenure,
            "monthly_charges": monthly,
            "total_charges": total,
            "num_support_tickets": tickets,
            "avg_monthly_usage_gb": usage,
            "contract_type": contract,
            "payment_method_risk": payment_risk,
            "days_since_last_login": np.round(last_login, 2),
            "payment_failures_90d": payment_failures,
            "avg_days_between_logins": login_gap,
            "discount_pct": discount,
            "support_ticket_growth": ticket_growth,
            LABEL_COLUMN: label,
        }
    )
    return frame.sort_values(TIMESTAMP_COLUMN, kind="stable").reset_index(drop=True)


def features_for(version_tag: str) -> list[str]:
    try:
        return list(FEATURE_SETS[version_tag])
    except KeyError as exc:
        raise ValueError(f"unknown model generation: {version_tag!r}") from exc


def feature_matrix(frame: pd.DataFrame, version_tag: str = "v2") -> np.ndarray:
    """Return features as float64 in contract order (raises on missing columns)."""
    columns = features_for(version_tag)
    missing = [c for c in columns if c not in frame.columns]
    if missing:
        raise ValueError(f"missing features: {missing}")
    return frame[columns].astype("float64").to_numpy()


def feature_spec(version_tag: str = "v2") -> dict:
    return {
        "model_schema_version": 1,
        "generation": version_tag,
        "entity": ENTITY_COLUMN,
        "features": features_for(version_tag),
        "bounds": {k: list(v) for k, v in FEATURE_BOUNDS.items()},
    }


def out_of_bounds(values: dict[str, float]) -> list[str]:
    """Return the list of features outside their expected bounds."""
    bad = []
    for name, value in values.items():
        low, high = FEATURE_BOUNDS.get(name, (float("-inf"), float("inf")))
        if value is None or not np.isfinite(value) or value < low or value > high:
            bad.append(name)
    return bad
