# Repository tour (for reviewers)

Ten minutes, in this order. Each step points at a file you can open while the
cluster is running.

1. **Pins and compatibility** - `versions.env` is the only place versions live.
   The KServe v0.13 matrix (k8s 1.29 / Istio 1.21 / Knative 1.13) is quoted at the
   top and re-asserted by `make preflight`.
2. **The promotion artefact** - `gitops/apps/churn-inference/inferenceservice.yaml`.
   Two lines matter: `MODEL_VERSION` and `canaryTrafficPercent`.
3. **The promotion logic** - `scripts/promote.sh` (shell orchestration) and
   `scripts/lib/promotion.py` (pure text rewrite, unit-tested). The script also
   records the time each phase took in `results/raw/promotion-*.json`.
4. **The traffic proof** - `src/loadgen/loadgen.py` (300 requests, one CSV row
   each) and `src/loadgen/verify_split.py` (asserts the share within tolerance).
5. **The shadow proof** - `src/router/app.py` (`_mirror`, `_record`,
   `/shadow/summary`) and `src/common/drift.py` (agreement, PSI).
6. **The features** - `src/common/features.py` is the single contract; v1 sees 8
   features, v2 sees 12 (four payment/engagement features from the same Feast view).
7. **The evidence** - `results/summary.md` (what a reviewer reads) and
   `results/summary.json` (what a script reads). `results/raw/*.json` are the
   per-scenario facts; `results/metrics/*.csv` are the raw measurements.
8. **The decisions** - `docs/adr/0001..0005`, especially 0003 (why shadow lives in
   the router) and 0004 (what the local substitutes change).
9. **The failure log** - `docs/RUNBOOK.md` troubleshooting table; every row is a
   failure that actually happened during this build.
10. **The interview prep** - `docs/INTERVIEW.md`, ten answers tied to the files
    above.
