#!/usr/bin/env bash
# user-service·point-command·point-query Ready 대기 — point-infra#279 (dr-runbook §2, 8단계)
# DB 를 쓰는 서비스는 승격 후 db-migration Job 성공 뒤 wave 1 로 배포된다 (ADR-0024). event-service 는 DR 제외 (ADR-0004).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/_dr-lib.sh"   # NS·DR_CLUSTER·dr_get_credentials

dr_get_credentials

# Deployment 는 ArgoCD 가 db-migration hook 성공 뒤에 만든다 → 승격 직후엔 아직 없을 수 있다. 생길 때까지 먼저 기다린다.
deadline=$(( $(date +%s) + ${DR_DEPLOY_TIMEOUT:-600} ))
for d in user-service point-command point-query; do
  until kubectl -n "${NS}" get "deploy/${d}" >/dev/null 2>&1; do
    [[ $(date +%s) -ge $deadline ]] && { echo "deploy/${d} 생성 대기 타임아웃 (ArgoCD apps-gcp-dr sync·db-migration Job 확인)" >&2; exit 1; }
    echo "[wait] deploy/${d} 생성 대기..."
    sleep 10
  done
  echo "[wait] deploy/${d} rollout"
  kubectl -n "${NS}" rollout status "deploy/${d}" --timeout="${DR_READY_TIMEOUT:-10m}"
done
echo "[wait] 3개 서비스 Ready"
