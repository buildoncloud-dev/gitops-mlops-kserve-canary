"""Static assertions over every manifest in the repo (runs in ~1s, no cluster)."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[2]
MANIFESTS = sorted(
    path for path in ROOT.rglob("*.yaml")
    if ".venv" not in path.parts and ".cache" not in path.parts and ".cluster" not in path.parts
    and "results" not in path.parts
)


def documents(path: Path):
    for document in yaml.safe_load_all(path.read_text(encoding="utf-8")):
        if document:
            yield document


def test_manifests_found():
    assert len(MANIFESTS) >= 8


@pytest.mark.parametrize("path", MANIFESTS, ids=lambda p: str(p.relative_to(ROOT)))
def test_yaml_parses(path: Path):
    assert list(documents(path)), f"{path} has no documents"


@pytest.mark.parametrize("path", MANIFESTS, ids=lambda p: str(p.relative_to(ROOT)))
def test_no_latest_tags(path: Path):
    for document in documents(path):
        for container in _containers(document):
            image = container.get("image", "")
            if image:
                assert not image.endswith(":latest"), f"{path}: image uses :latest ({image})"
                assert ":" in image.split("/")[-1] or "@sha256" in image, f"{path}: unpinned image {image}"


def test_inferenceservice_resources_are_bounded():
    isvc = next(documents(ROOT / "gitops/apps/churn-inference/inferenceservice.yaml"))
    container = isvc["spec"]["predictor"]["containers"][0]
    assert container["resources"]["requests"]["memory"].endswith("Mi")
    assert container["resources"]["limits"]["memory"].endswith("Mi")
    assert container["readinessProbe"]["httpGet"]["path"] == "/healthz"


def test_canary_percent_is_a_known_stage():
    isvc = next(documents(ROOT / "gitops/apps/churn-inference/inferenceservice.yaml"))
    assert isvc["spec"]["predictor"]["canaryTrafficPercent"] in (0, 10, 50, 100)


def test_argocd_application_points_at_the_app_path():
    app = next(documents(ROOT / "gitops/argocd/application.yaml"))
    assert app["spec"]["source"]["path"] == "gitops/apps/churn-inference"
    assert app["spec"]["syncPolicy"]["automated"]["selfHeal"] is True


def test_dashboard_json_has_the_four_slis():
    import json
    dashboard = json.loads((ROOT / "manifests/local/dashboards/churn-canary.json").read_text())
    titles = " ".join(panel["title"].lower() for panel in dashboard["panels"])
    for expected in ("latency", "error rate", "agreement", "psi"):
        assert expected in titles, f"dashboard is missing a panel for {expected}"


def _containers(document: dict):
    """Yield every container dict found anywhere in a Kubernetes object."""
    stack = [document]
    while stack:
        node = stack.pop()
        if isinstance(node, dict):
            if "image" in node and ("name" in node or "command" in node or "args" in node):
                yield node
            stack.extend(node.values())
        elif isinstance(node, list):
            stack.extend(node)
