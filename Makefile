SHELL := /bin/bash
.DEFAULT_GOAL := help
.NOTPARALLEL:

# Load local config so `make promote CANARY=10` shares the same env as scripts.
-include .env
export

.PHONY: help preflight venv up compose cluster images seed deploy argo status \
        demo test test-unit lint report promote canary shadow rollback \
        fast-reset logs clean clean-all

help: ## List targets
	@echo "gitops-mlops-kserve-canary - model registry -> GitOps -> KServe canary/shadow"
	@echo
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) \
	  | sort | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'
	@echo
	@echo "Typical flow:  make up  ->  make demo  ->  make test  ->  make report"

preflight: ## Fail-fast host/tool/version-matrix check (<2 min)
	@bash scripts/preflight.sh

venv: ## Create .venv with pinned tooling (idempotent, ~60s first time)
	@bash scripts/venv.sh

compose: ## Docker Compose: Postgres, MinIO, MLflow, Redis
	@bash scripts/compose.sh

cluster: ## kind + Istio + Knative Serving/net-istio + cert-manager + KServe + ArgoCD + Gitea + Prometheus/Grafana
	@bash scripts/cluster.sh ensure

images: ## Build app images and push them to the local kind registry
	@bash scripts/images.sh

seed: ## Train v1/v2, register in MLflow with aliases, materialize Feast -> Redis
	@bash scripts/seed.sh

deploy: ## Render local bridge + apply ArgoCD Application (GitOps owns the serving manifests)
	@bash scripts/deploy.sh

argo: ## Force an ArgoCD sync and wait for Synced/Healthy
	@bash scripts/argo.sh sync

up: ## Full idempotent bring-up (compose + cluster + seed + images + deploy)
	@bash scripts/up.sh

status: ## Show cluster/workload state
	@bash scripts/status.sh

demo: ## End-to-end walkthrough, evidence written to results/ (never fails the shell)
	@bash scripts/suite.sh --mode demo

test: ## Assert every scenario, evidence to results/, non-zero exit on failure (SCENARIO=name for one)
	@bash scripts/suite.sh --mode test $(if $(SCENARIO),--scenario $(SCENARIO),)

test-unit: ## Static + unit tests only, no cluster (target: <60s)
	@bash scripts/test-unit.sh

lint: ## shellcheck + yamllint + kubeconform + python compile (skips missing tools)
	@bash scripts/lint.sh

promote: ## Promote a model version through GitOps: make promote CANARY=10 [VERSION=2]
	@bash scripts/promote.sh --percent $(or $(CANARY),10) $(if $(VERSION),--version $(VERSION),)

canary: ## Drive 10 -> 50 -> 100 through GitOps, verifying traffic each step
	@bash scripts/canary-rollout.sh

shadow: ## Mirror production traffic to v2 and log prediction drift
	@bash scripts/shadow.sh

rollback: ## Git-revert the last promotion and verify traffic returns to v1
	@bash scripts/promote.sh --rollback

fast-reset: ## Reset app/test state without recreating the cluster (<30s)
	@bash scripts/fast-reset.sh

report: ## Regenerate summary, charts and diagrams from results/raw
	@$(shell test -x .venv/bin/python && echo .venv/bin/python || echo python3) scripts/report.py

logs: ## Tail the most recent scenario log
	@ls -1t results/logs/*.log 2>/dev/null | head -1 | xargs -r tail -n 80

clean: ## Delete the kind cluster + compose stack, keep results/
	@bash scripts/clean.sh

clean-temp: ## Remove cluster, volumes, images, venv and caches - keep results/
	@bash scripts/clean.sh --keep-results

clean-all: ## clean + delete results/, .venv, .cache, local images
	@bash scripts/clean.sh --all
