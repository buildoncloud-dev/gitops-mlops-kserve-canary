#!/usr/bin/env python3
"""Train two churn models and publish them to the MLflow registry.

* v1: logistic regression  -> alias ``Production`` (what is live today)
* v2: gradient boosting     -> alias ``Staging``    (the challenger to promote)

The script is idempotent in the useful sense: re-running it creates new model
versions and moves the aliases, which is exactly what a retraining pipeline
does. It also writes the deterministic dataset that Feast serves, so the
offline and online paths cannot drift apart by construction.

Usage:
    python src/train/train.py --publish
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

import joblib
import mlflow
import mlflow.sklearn
import numpy as np
import pandas as pd
from mlflow.tracking import MlflowClient
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, f1_score, precision_score, recall_score, roc_auc_score
from sklearn.model_selection import train_test_split
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))

from common.features import (  # noqa: E402
    ENTITY_COLUMN,
    FEATURE_SETS,
    FEATURES,
    LABEL_COLUMN,
    TIMESTAMP_COLUMN,
    feature_matrix,
    feature_spec,
    features_for,
    synthetic_frame,
)

DEFAULT_DATA = ROOT / "src/feature_repo/data/churn_features.parquet"
DEFAULT_REPORT = ROOT / "results/raw/training.json"


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 16), b""):
            digest.update(chunk)
    return digest.hexdigest()


def build_model(version_tag: str):
    if version_tag == "v1":
        return Pipeline(
            steps=[
                ("scale", StandardScaler()),
                ("clf", LogisticRegression(max_iter=500, random_state=42)),
            ]
        )
    if version_tag == "v2":
        return HistGradientBoostingClassifier(
            max_depth=3, learning_rate=0.06, max_iter=150, random_state=42
        )
    raise ValueError(f"unknown version tag: {version_tag}")


def evaluate(model, x_test: np.ndarray, y_test: np.ndarray) -> dict:
    proba = model.predict_proba(x_test)[:, 1]
    labels = (proba >= 0.5).astype(int)
    return {
        "roc_auc": round(float(roc_auc_score(y_test, proba)), 4),
        "accuracy": round(float(accuracy_score(y_test, labels)), 4),
        "f1": round(float(f1_score(y_test, labels)), 4),
        "precision": round(float(precision_score(y_test, labels)), 4),
        "recall": round(float(recall_score(y_test, labels)), 4),
    }


def publish(version_tag: str, model, metrics: dict, frame: pd.DataFrame, dataset_hash: str,
            tracking_uri: str, model_name: str, experiment: str, alias: str) -> dict:
    mlflow.set_tracking_uri(tracking_uri)
    mlflow.set_experiment(experiment)
    run_name = f"{model_name}-{version_tag}-{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}"

    with mlflow.start_run(run_name=run_name) as run:
        mlflow.log_params({"version_tag": version_tag, "rows": len(frame),
                           "features": len(features_for(version_tag)),
                           "feature_set": ",".join(features_for(version_tag))})
        mlflow.log_metrics(metrics)
        mlflow.set_tags(
            {
                "version_tag": version_tag,
                "dataset_sha256": dataset_hash,
                "git_sha": os.environ.get("GIT_SHA", "unknown"),
            }
        )
        mlflow.sklearn.log_model(sk_model=model, artifact_path="model")
        # The predictor loads this plain pickle (no mlflow dependency in the pod).
        with tempfile.TemporaryDirectory() as tmp:
            pickle_path = Path(tmp) / "model.pkl"
            joblib.dump(model, pickle_path)
            mlflow.log_artifact(str(pickle_path), artifact_path="model")
            spec_path = Path(tmp) / "feature_spec.json"
            spec_path.write_text(json.dumps(feature_spec(version_tag), indent=2), encoding="utf-8")
            mlflow.log_artifact(str(spec_path), artifact_path="model")
        run_id = run.info.run_id

    client = MlflowClient(tracking_uri=tracking_uri)
    try:
        client.create_registered_model(model_name)
    except mlflow.exceptions.MlflowException:
        pass  # already exists
    version = client.create_model_version(
        name=model_name,
        source=f"runs:/{run_id}/model",
        run_id=run_id,
        description=f"{version_tag} trained {datetime.now(timezone.utc):%Y-%m-%dT%H:%M:%SZ}",
    )
    client.set_model_version_tag(model_name, version.version, "version_tag", version_tag)
    client.set_registered_model_alias(model_name, alias, version.version)
    return {"version": int(version.version), "run_id": run_id, "alias": alias, "metrics": metrics}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rows", type=int, default=1000, help="dataset rows (POC default: 1000)")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--data-out", type=Path, default=DEFAULT_DATA)
    parser.add_argument("--report", type=Path, default=DEFAULT_REPORT)
    parser.add_argument("--tracking-uri", default=os.environ.get("MLFLOW_TRACKING_URI", "http://localhost:5000"))
    parser.add_argument("--model-name", default=os.environ.get("MODEL_NAME", "churn-classifier"))
    parser.add_argument("--experiment", default=os.environ.get("MLFLOW_EXPERIMENT", "churn-forecast-poc"))
    parser.add_argument("--publish", action="store_true", help="register both versions and move aliases")
    args = parser.parse_args()

    frame = synthetic_frame(rows=args.rows, seed=args.seed)
    args.data_out.parent.mkdir(parents=True, exist_ok=True)
    frame.to_parquet(args.data_out, index=False)
    dataset_hash = sha256_of(args.data_out)

    y = frame[LABEL_COLUMN].to_numpy()
    results: dict = {
        "generated_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "dataset": {
            "path": str(args.data_out.relative_to(ROOT)),
            "rows": int(len(frame)),
            "features": len(FEATURES),
            "churn_rate": round(float(y.mean()), 4),
            "sha256": dataset_hash,
        },
        "versions": [],
    }

    for version_tag, alias in (("v1", "Production"), ("v2", "Staging")):
        columns = features_for(version_tag)
        x = feature_matrix(frame, version_tag)
        x_train, x_test, y_train, y_test = train_test_split(
            x, y, test_size=0.2, random_state=args.seed, stratify=y
        )
        model = build_model(version_tag)
        model.fit(x_train, y_train)
        metrics = evaluate(model, x_test, y_test)
        metrics["features"] = len(columns)
        entry = {"version_tag": version_tag, "feature_set": columns, "metrics": metrics}
        if args.publish:
            entry.update(
                publish(
                    version_tag=version_tag,
                    model=model,
                    metrics=metrics,
                    frame=frame,
                    dataset_hash=dataset_hash,
                    tracking_uri=args.tracking_uri,
                    model_name=args.model_name,
                    experiment=args.experiment,
                    alias=alias,
                )
            )
        results["versions"].append(entry)

    results["model_name"] = args.model_name
    results["tracking_uri"] = args.tracking_uri
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(results, indent=2), encoding="utf-8")

    header = f"{'version':8} {'features':>8} {'auc':>7} {'f1':>7} {'prec':>7} {'recall':>7} {'alias':>11} {'registry':>9}"
    print(header)
    print("-" * len(header))
    for entry in results["versions"]:
        m = entry["metrics"]
        alias = next((a for v, a in (("v1", "Production"), ("v2", "Staging")) if v == entry["version_tag"]), "")
        print(
            f"{entry['version_tag']:8} {m['features']:>8} {m['roc_auc']:>7.4f} {m['f1']:>7.4f} {m['precision']:>7.4f} "
            f"{m['recall']:>7.4f} {alias:>11} {str(entry.get('version', '-')):>9}"
        )
    print(f"\ndataset: {len(frame)} rows @ {args.data_out} (sha256 {dataset_hash[:12]})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
