"""Feast definitions for the churn POC.

Offline store: the parquet file written by src/train/train.py.
Online store:  Redis (compose) -> materialised by `feast materialize`.
Entity key:    customer_id, which is exactly what the predictor receives.
"""
from __future__ import annotations

import os
import sys
from datetime import timedelta

from feast import Entity, FeatureView, Field, FileSource
from feast.types import Float64

sys.path.insert(0, os.path.abspath(os.path.join(os.path.dirname(__file__), "..")))
from common.features import ENTITY_COLUMN, FEATURES  # noqa: E402

DATA_PATH = os.path.join(os.path.dirname(__file__), "data", "churn_features.parquet")

customer = Entity(
    name="customer",
    join_keys=[ENTITY_COLUMN],
    description="Customer id used by the scoring API",
)

source = FileSource(
    name="churn_features_source",
    path=DATA_PATH,
    timestamp_field="event_timestamp",
)

churn_features = FeatureView(
    name="churn_features",
    entities=[customer],
    ttl=timedelta(days=365),
    schema=[Field(name=feature, dtype=Float64) for feature in FEATURES],
    source=source,
    online=True,
    tags={"owner": "ml-platform", "poc": "gitops-mlops-kserve-canary"},
)
