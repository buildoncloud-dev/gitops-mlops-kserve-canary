#!/usr/bin/env bash
# Train v1/v2, register them in MLflow with aliases, then materialise Feast
# features into Redis. Idempotent: re-running adds new model versions (like a
# retraining pipeline) and re-materialises the same offline data.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

need python3 curl
PY=$(venv_py)

poll 120 2 "mlflow /health" curl -fsS -m 3 "${MLFLOW_TRACKING_URI}/health" || die "MLflow is not up - run 'make compose'"
poll 60 2 "redis PING" bash -c "docker exec mlops-redis redis-cli ping | grep -q PONG" || die "Redis is not up - run 'make compose'"

started=$(date +%s)
log "seed: training v1 (logistic regression) + v2 (gradient boosting) on 1,000 rows"
GIT_SHA="$(git -C "${ROOT}" rev-parse --short HEAD 2>/dev/null || echo unknown)" \
  "${PY}" "${ROOT}/src/train/train.py" --publish --rows 1000 \
  > "${LOG_DIR}/training.log" 2>&1 || { tail -30 "${LOG_DIR}/training.log"; die "training failed"; }
tail -n 8 "${LOG_DIR}/training.log"
log "seed: training took $(( $(date +%s) - started ))s"

# --- Feast: apply definitions, then materialise the tiny offline dataset ------
log "seed: feast apply + materialize (1,000 rows -> Redis)"
(
  cd "${ROOT}/src/feature_repo"
  "$(dirname "${PY}")/feast" apply > "${LOG_DIR}/feast-apply.log" 2>&1
  "$(dirname "${PY}")/feast" materialize 2026-08-01T00:00:00 2026-11-21T00:00:00 > "${LOG_DIR}/feast-materialize.log" 2>&1
) || { tail -20 "${LOG_DIR}/feast-apply.log" "${LOG_DIR}/feast-materialize.log"; die "feast apply/materialize failed"; }

# --- Online vs offline consistency check ------------------------------------
"${PY}" "${ROOT}/scripts/lib/feature_check.py" \
  --repo "${ROOT}/src/feature_repo" \
  --parquet "${ROOT}/src/feature_repo/data/churn_features.parquet" \
  --out "${RAW_DIR}/feast.json" \
  --csv "${METRICS_DIR}/feature-latency.csv" \
  | redact

redis_keys=$(docker exec mlops-redis redis-cli --scan --pattern 'churn_poc*' 2>/dev/null | wc -l)
log "seed: redis online keys = ${redis_keys}"

# Training metrics table for the report.
"${PY}" - <<'PY'
import csv, json, pathlib
raw = json.loads(pathlib.Path("results/raw/training.json").read_text())
out = pathlib.Path("results/metrics/training.csv")
out.parent.mkdir(parents=True, exist_ok=True)
with out.open("w", newline="") as handle:
    writer = csv.writer(handle)
    writer.writerow(["version_tag", "registry_version", "alias", "roc_auc", "accuracy", "f1", "precision", "recall", "features", "dataset_rows"])
    aliases = {"v1": "Production", "v2": "Staging"}
    for entry in raw["versions"]:
        m = entry["metrics"]
        writer.writerow([entry["version_tag"], entry.get("version", ""), aliases[entry["version_tag"]],
                         m["roc_auc"], m["accuracy"], m["f1"], m["precision"], m["recall"],
                         m.get("features", ""), raw["dataset"]["rows"]])
print(f"seed: wrote {out}")
PY

log "seed: done ($(( $(date +%s) - started ))s total)"
