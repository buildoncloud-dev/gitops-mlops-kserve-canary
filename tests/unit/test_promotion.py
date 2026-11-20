"""Unit tests for the promotion logic (no cluster, no network)."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "lib"))

import promotion  # noqa: E402

MANIFEST = ROOT / "gitops/apps/churn-inference/inferenceservice.yaml"


@pytest.fixture(scope="module")
def manifest_text() -> str:
    return MANIFEST.read_text(encoding="utf-8")


def test_manifest_is_valid_yaml_and_annotated(manifest_text):
    documents = list(yaml.safe_load_all(manifest_text))
    assert len(documents) == 1
    isvc = documents[0]
    assert isvc["kind"] == "InferenceService"
    assert isvc["metadata"]["annotations"]["serving.kserve.io/deploymentMode"] == "Serverless"
    predictor = isvc["spec"]["predictor"]
    assert predictor["minReplicas"] == 1, "POC rule: never scale to zero during verification"
    env = {item["name"]: item["value"] for item in predictor["containers"][0]["env"]}
    assert env["MODEL_VERSION"].isdigit()
    assert "localhost:5001/" in predictor["containers"][0]["image"]


def test_update_manifest_text_sets_both_fields(manifest_text):
    updated = promotion.update_manifest_text(manifest_text, "2", 50)
    values = promotion.read_manifest_values(updated)
    assert values == {"model_version": "2", "canary_percent": 50}
    # Only the field changes: exactly one canaryTrafficPercent field, comment intact.
    assert len(promotion.CANARY_RE.findall(updated)) == 1
    assert "canaryTrafficPercent is the rollout stage" in updated


def test_update_is_idempotent(manifest_text):
    once = promotion.update_manifest_text(manifest_text, "2", 100)
    twice = promotion.update_manifest_text(once, "2", 100)
    assert once == twice


def test_rejects_bad_percent(manifest_text):
    with pytest.raises(promotion.PromotionError):
        promotion.update_manifest_text(manifest_text, "2", 25)


def test_rejects_non_numeric_version(manifest_text):
    with pytest.raises(promotion.PromotionError):
        promotion.update_manifest_text(manifest_text, "alias:Staging", 10)


def test_rejects_manifest_without_fields():
    with pytest.raises(promotion.PromotionError):
        promotion.update_manifest_text("kind: ConfigMap\n", "1", 10)


@pytest.mark.parametrize("percent,expected", [(0, {"canary": 0, "stable": 100}),
                                              (10, {"canary": 10, "stable": 90}),
                                              (50, {"canary": 50, "stable": 50}),
                                              (100, {"canary": 100, "stable": 0})])
def test_expected_share(percent, expected):
    assert promotion.expected_share(percent) == expected
