#!/usr/bin/env python3
"""Regenerate results/summary.md, results/summary.json, charts and diagrams.

Only reads raw evidence written by the scenario scripts (results/raw, results/metrics)
so `make report` never invents a number. Safe to run repeatedly and offline.
"""
from __future__ import annotations

import csv
import json
import platform
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "results"
RAW = RESULTS / "raw"
METRICS = RESULTS / "metrics"
CHARTS = RESULTS / "charts"
DIAGRAMS = RESULTS / "diagrams"
DASHBOARDS = RESULTS / "dashboards"

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402


def load_json(path: Path) -> dict | None:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return None


def scenarios() -> list[dict]:
    found = []
    for path in sorted(RAW.glob("*.json")):
        payload = load_json(path)
        if payload and "scenario" in payload:
            found.append(payload)
    order = ["baseline", "registry-aliases", "feast-online", "serving-ready",
             "canary-10", "canary-50", "canary-100", "shadow", "rollback", "metrics", "up-noop"]
    return sorted(found, key=lambda item: (order.index(item["scenario"]) if item["scenario"] in order else 99,
                                           item["scenario"]))


def host_info() -> dict:
    mem_kb = 0
    try:
        for line in Path("/proc/meminfo").read_text().splitlines():
            if line.startswith("MemTotal"):
                mem_kb = int(line.split()[1])
    except Exception:
        pass
    return {
        "hostname": platform.node(),
        "platform": f"{platform.system()} {platform.release()}",
        "python": platform.python_version(),
        "cpu_count": __import__("os").cpu_count(),
        "memory_gib": round(mem_kb / 1024 / 1024, 1) if mem_kb else None,
    }


def tool_versions() -> dict:
    versions = {}
    for tool, args in (("docker", ["docker", "version", "--format", "{{.Server.Version}}"]),
                       ("kind", ["kind", "version"]),
                       ("kubectl", ["kubectl", "version", "--client", "-o", "yaml"]),
                       ("helm", ["helm", "version", "--short"])):
        try:
            out = subprocess.run(args, capture_output=True, text=True, timeout=10).stdout.strip()
            versions[tool] = out.splitlines()[0] if out else "unknown"
        except Exception:
            versions[tool] = "unavailable"
    for name, path in (("istio", "versions.env"), ("knative", "versions.env"), ("kserve", "versions.env")):
        versions[name] = next((line.split("=", 1)[1] for line in (ROOT / path).read_text().splitlines()
                               if line.startswith(f"{name.upper()}_VERSION=")), "unknown")
    return versions


def chart(name: str, title: str, ylabel: str, xlabels: list[str], series: dict[str, list[float]]) -> Path | None:
    if not series or not any(series.values()):
        return None
    CHARTS.mkdir(parents=True, exist_ok=True)
    fig, ax = plt.subplots(figsize=(7.5, 3.8), dpi=130)
    width = 0.8 / max(len(series), 1)
    for index, (label, values) in enumerate(series.items()):
        positions = [x + index * width for x in range(len(xlabels))]
        ax.bar(positions, values, width=width, label=label)
    ax.set_xticks([x + width * (len(series) - 1) / 2 for x in range(len(xlabels))])
    ax.set_xticklabels(xlabels, fontsize=8)
    ax.set_ylabel(ylabel)
    ax.set_title(title, fontsize=10)
    ax.legend(fontsize=8, frameon=False)
    ax.grid(axis="y", alpha=0.25)
    fig.tight_layout()
    target = CHARTS / f"{name}.png"
    fig.savefig(target, bbox_inches="tight")
    plt.close(fig)
    return target


def chart_latency(path: Path) -> Path | None:
    if not path.exists():
        return None
    rows = list(csv.DictReader(path.open()))
    values = [float(row["latency_ms"]) for row in rows if row["http_status"] == "200"]
    if not values:
        return None
    fig, ax = plt.subplots(figsize=(7.5, 3.4), dpi=130)
    ax.hist(values, bins=40, color="#2f6f9f")
    ax.set_xlabel("request latency (ms) - ingress -> KServe -> Feast -> model")
    ax.set_ylabel("requests")
    ax.set_title(f"Latency distribution ({len(values)} requests)", fontsize=10)
    ax.grid(alpha=0.25)
    fig.tight_layout()
    target = CHARTS / "latency-distribution.png"
    fig.savefig(target, bbox_inches="tight")
    plt.close(fig)
    return target


def chart_shadow_deltas() -> Path | None:
    path = METRICS / "shadow-comparisons.jsonl"
    if not path.exists():
        return None
    deltas, probs = [], []
    for line in path.read_text(encoding="utf-8").splitlines():
        try:
            entry = json.loads(line)
        except json.JSONDecodeError:
            continue
        deltas.append(entry["abs_delta"])
        probs.append(entry["primary_probability"])
    if not deltas:
        return None
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(9.5, 3.4), dpi=130)
    ax1.hist(deltas, bins=30, color="#9f6f2f")
    ax1.set_xlabel("|p(primary) - p(shadow)|")
    ax1.set_ylabel("requests")
    ax1.set_title("Shadow probability delta", fontsize=10)
    ax2.hist(probs, bins=20, color="#2f6f9f")
    ax2.set_xlabel("p(churn) - primary")
    ax2.set_title("Prediction distribution observed", fontsize=10)
    for ax in (ax1, ax2):
        ax.grid(alpha=0.25)
    fig.tight_layout()
    target = CHARTS / "shadow-drift.png"
    fig.savefig(target, bbox_inches="tight")
    plt.close(fig)
    return target


def render_diagrams() -> list[dict]:
    """Mermaid (source of truth) -> SVG/PNG. Uses mmdc, then Kroki, else records the gap."""
    rendered = []
    sources = sorted((ROOT / "docs" / "diagrams").glob("*.mmd"))
    DIAGRAMS.mkdir(parents=True, exist_ok=True)
    for source in sources:
        shutil.copy2(source, DIAGRAMS / source.name)
        target = DIAGRAMS / f"{source.stem}.png"
        entry = {"source": str(source.relative_to(ROOT)), "target": str(target.relative_to(ROOT)),
                 "renderer": None, "ok": False}
        if shutil.which("mmdc"):
            try:
                subprocess.run(["mmdc", "-i", str(source), "-o", str(target), "-b", "white", "-s", "2"],
                               check=True, timeout=180, capture_output=True)
                entry.update(renderer="mermaid-cli", ok=target.exists())
            except Exception as exc:  # noqa: BLE001
                entry["error"] = str(exc)[:200]
        if not entry["ok"]:
            try:
                import urllib.request
                request = urllib.request.Request(
                    "https://kroki.io/mermaid/png",
                    data=source.read_bytes(),
                    headers={"Content-Type": "text/plain"},
                )
                with urllib.request.urlopen(request, timeout=60) as response:
                    target.write_bytes(response.read())
                entry.update(renderer="kroki.io", ok=target.exists())
            except Exception as exc:  # noqa: BLE001
                entry.setdefault("error", "")
                entry["error"] = f"{entry.get('error', '')} kroki: {type(exc).__name__}".strip()
        rendered.append(entry)
    return rendered


def md_table(rows: list[list[str]], header: list[str]) -> str:
    lines = ["| " + " | ".join(header) + " |", "|" + "|".join(["---"] * len(header)) + "|"]
    for row in rows:
        lines.append("| " + " | ".join(str(cell).replace("|", "\\|") for cell in row) + " |")
    return "\n".join(lines)


def main() -> int:
    RAW.mkdir(parents=True, exist_ok=True)
    items = scenarios()
    up_timing = load_json(RAW / "up-timing.json") or {"phases": [], "total_seconds": 0}
    training = load_json(RAW / "training.json")
    feast = load_json(RAW / "feast.json")
    shadow = load_json(RAW / "shadow-summary.json")

    passed = sum(1 for item in items if item["status"] == "PASS")
    failed = sum(1 for item in items if item["status"] == "FAIL")
    skipped = sum(1 for item in items if item["status"] == "SKIP")

    # --- charts -------------------------------------------------------------
    charts = []
    if training:
        labels = [entry["version_tag"] for entry in training["versions"]]
        charts.append(chart("training-quality", "Model quality (held-out 20%)", "score", labels,
                            {"ROC AUC": [entry["metrics"]["roc_auc"] for entry in training["versions"]],
                             "F1": [entry["metrics"]["f1"] for entry in training["versions"]]}))
    stages, canary_share, stable_share = [], [], []
    for percent in (10, 50, 100):
        split = load_json(RAW / f"split-canary-{percent}.json")
        if not split:
            continue
        stages.append(f"{percent}%")
        shares = {item["version"]: item["actual_pct"] for item in split["expectations"]}
        production = load_json(RAW / "promotion-100.json")
        canary_version = (production or {}).get("details", {}).get("model_version")
        canary_share.append(max(shares.values()) if percent == 100 else min(shares.values()))
        stable_share.append(0.0 if percent == 100 else max(shares.values()))
    if stages:
        charts.append(chart("canary-split", "Measured traffic share per canary stage (300 requests each)",
                            "% of requests", stages, {"canary (new revision)": canary_share,
                                                      "stable revision": stable_share}))
    traffic = METRICS / "traffic-canary-100.csv"
    charts.append(chart_latency(traffic if traffic.exists() else METRICS / "traffic-canary-10.csv"))
    charts.append(chart_shadow_deltas())
    if feast:
        charts.append(chart("feature-lookup", "Feast online-store lookup latency (50 entities)", "ms",
                            ["mean", "p95", "max"],
                            {"lookup": [feast["lookup_ms"]["mean"], feast["lookup_ms"]["p95"], feast["lookup_ms"]["max"]]}))
    charts = [c for c in charts if c]

    diagrams = render_diagrams()
    # Dashboards are files in git; mirror them into results/ as evidence.
    DASHBOARDS.mkdir(parents=True, exist_ok=True)
    for dashboard in (ROOT / "manifests" / "local" / "dashboards").glob("*.json"):
        shutil.copy2(dashboard, DASHBOARDS / dashboard.name)

    # --- summary ------------------------------------------------------------
    generated = datetime.now(timezone.utc).isoformat(timespec="seconds")
    summary = {
        "generated_at": generated,
        "run_date": datetime.now(timezone.utc).strftime("%Y-%m-%d"),
        "host": host_info(),
        "tools": tool_versions(),
        "version_matrix": {"kubernetes": "1.29.8", "istio": "1.21.3", "knative": "1.13.1",
                           "kserve": "0.13.0", "cert_manager": "1.14.5", "argocd": "2.12.3"},
        "scenarios": items,
        "totals": {"pass": passed, "fail": failed, "skip": skipped, "count": len(items)},
        "up_timing": up_timing,
        "training": training,
        "feast": feast,
        "shadow": shadow,
        "charts": [str(path.relative_to(ROOT)) for path in charts],
        "diagrams": diagrams,
        "dashboards": [str(path.relative_to(ROOT)) for path in sorted(DASHBOARDS.glob("*.json"))],
    }
    (RESULTS / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")

    lines = [f"# Results - {summary['run_date']}", "",
             f"Generated {generated} from `results/raw/*.json` by `make report`.", ""]
    lines += ["## Scenarios", ""]
    if items:
        lines.append(md_table(
            [[item["scenario"], item["expected"], item["actual"], item["status"], f"{item['duration_s']}s"]
             for item in items],
            ["scenario", "expected", "actual", "result", "duration"]))
        lines += ["", f"**{passed}/{len(items)} passed** ({failed} failed, {skipped} skipped)."]
    else:
        lines.append("_No scenario results yet - run `make test`._")

    lines += ["", "## Bring-up timing", ""]
    phases = up_timing.get("phases", [])
    if phases:
        lines.append(md_table(
            [[row["phase"], f"{row['seconds']}s", f"{row.get('budget_seconds') or '-'}s",
              "OVER" if row.get("over_budget") else "ok"] for row in phases],
            ["phase", "measured", "budget", "flag"]))
        lines.append("")
        lines.append(f"Total cold/warm `make up`: **{up_timing.get('total_seconds', 0)}s** "
                     f"(re-run on a healthy stack: see the `up-noop` scenario).")
    else:
        lines.append("_No timing data yet._")

    if training:
        lines += ["", "## Model quality", "",
                  md_table([[entry["version_tag"], entry.get("version", "-"),
                             entry["metrics"]["roc_auc"], entry["metrics"]["f1"],
                             entry["metrics"]["precision"], entry["metrics"]["recall"]]
                            for entry in training["versions"]],
                           ["version", "registry version", "roc_auc", "f1", "precision", "recall"])]
        lines += ["", f"Dataset: {training['dataset']['rows']} rows, {training['dataset']['features']} features, "
                      f"churn rate {training['dataset']['churn_rate']}, sha256 `{training['dataset']['sha256'][:16]}`."]

    if feast:
        lines += ["", "## Feast online store", "",
                  f"- entities checked offline vs online: **{feast['checked_entities']}**",
                  f"- mismatches: **{feast['mismatches']}** (max abs delta {feast['max_abs_delta']})",
                  f"- lookup latency: mean {feast['lookup_ms']['mean']} ms, p95 {feast['lookup_ms']['p95']} ms"]

    if shadow:
        lines += ["", "## Shadow comparison", "",
                  f"- comparisons: **{shadow['totals']['compared']}**",
                  f"- label agreement: **{shadow['agreement']}**",
                  f"- mean |delta p|: {shadow['mean_abs_delta']}, p95 {shadow['p95_abs_delta']}, PSI {shadow['psi']}"]

    lines += ["", "## Charts", ""]
    if charts:
        for path in charts:
            lines.append(f"![{path.stem}]({path.relative_to(RESULTS).as_posix()})")
            lines.append("")
    else:
        lines.append("_No charts (no metric CSVs yet)._")

    lines += ["", "## Diagrams", ""]
    if diagrams:
        for entry in diagrams:
            status = f"rendered with {entry['renderer']}" if entry["ok"] else f"NOT rendered ({entry.get('error', 'no renderer')})"
            lines.append(f"- `{entry['source']}` -> `{entry['target']}` ({status})")
    else:
        lines.append("_No Mermaid sources found._")

    missing = [entry for entry in diagrams if not entry["ok"]]
    lines += ["", "## Not verified", ""]
    lines.append("- Grafana dashboard PNG rendering: no `grafana-image-renderer` in the pinned image, "
                 "so `results/charts/*.png` (matplotlib, from the same Prometheus/HTTP data) are the visual evidence. "
                 "Dashboard JSON is in `results/dashboards/` and is provisioned into Grafana.")
    if missing:
        lines.append(f"- Mermaid rendering unavailable for {len(missing)} diagram(s): see above.")
    lines.append("- Everything else in `results/` comes from executed commands; see `results/logs/`.")

    (RESULTS / "summary.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"report: wrote results/summary.md and summary.json ({passed}/{len(items)} scenarios passed, "
          f"{len(charts)} charts, {len(diagrams)} diagrams)")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
