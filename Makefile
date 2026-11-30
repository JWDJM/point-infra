.PHONY: load-test tf-fmt tf-plan-main sync-ai-rules

load-test:
	k6 run load-test/k6/s2-event-spike.js

tf-fmt:
	terraform fmt -recursive infra/terraform

tf-plan-main:  # aws-prod 계층 plan (ADR-0023)
	for l in 10-network 20-data 30-cluster; do (cd infra/terraform/envs/aws-prod/$$l && terraform init && terraform plan) || exit 1; done

# 공통 AI 규칙을 형제 레포(../point-backend, ../point-frontend)에 동기화
sync-ai-rules:
	./scripts/sync-ai-rules.sh
