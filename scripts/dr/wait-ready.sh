#!/usr/bin/env bash
# user-service·point-command·point-query Ready 대기 — point-infra#279 (dr-runbook §2, 8단계)
# DB 를 쓰는 서비스는 승격 후 db-migration Job 성공 뒤 wave 1 로 배포된다 (ADR-0024). event-service 는 DR 제외 (ADR-0004).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/_dr-lib.sh"   # NS·DR_CLUSTER·dr_get_credentials

dr_get_credentials

for d in user-service point-command point-query; do
  echo "[wait] deploy/${d} rollout"
  kubectl -n "${NS}" rollout status "deploy/${d}" --timeout="${DR_READY_TIMEOUT:-10m}"
done
echo "[wait] 3개 서비스 Ready"
