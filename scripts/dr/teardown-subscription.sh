#!/usr/bin/env bash
# DR 승격 전 구독 해제 — 운영자(사람)만, AGENTS §4.1 ③ (point-infra#279)
#
# 왜 사람이: Cloud SQL 은 non-superuser 로 구독 소유권을 넘기지 못한다(42501) → point_migrator 로는 해제 불가 (ADR-0029 폴백).
# 왜 GKE 임시 파드: 실제 장애에는 AWS(EKS·VPN)가 죽어 있어 평시 경로(EKS 임시 파드)를 못 쓴다.
#   Cloud SQL 은 Private IP 전용 → dr-failover [4-5] 가 만든 GKE 안에서 접속한다. GKE API 는 DNS 엔드포인트 + IAM 이라
#   AWS 와 무관하게 로컬 PC·Cloud Shell 어디서든 붙는다 (ADR-0010).
# 언제: dr-failover 가 [7] 의 "구독 해제 대기" 를 Step Summary 에 띄우면 바로. 승격 Job 이 구독이 없어질 때까지 기다린다.
#
# 필요: gcloud 로그인, kubectl, gke-gcloud-auth-plugin. 비밀번호는 psql 이 물어볼 때 입력 (명령줄·셸 기록에 남기지 않는다)
# usage: ./scripts/dr/teardown-subscription.sh          (DR_PG_ADMIN 기본 postgres, CLOUDSQL_INSTANCE 기본 point-dr-pg)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/_dr-lib.sh"   # NS·PG_IMAGE·DR_CLUSTER·dr_get_credentials·dr_wait_namespace

INSTANCE="${CLOUDSQL_INSTANCE:-point-dr-pg}"
ADMIN="${DR_PG_ADMIN:-postgres}"

dr_get_credentials
dr_wait_namespace
HOST="$(gcloud sql instances list --flatten=ipAddresses \
  --filter="name=${INSTANCE} AND ipAddresses.type=PRIVATE" --format='value(ipAddresses.ipAddress)')"
[[ -n "$HOST" ]] || { echo "Cloud SQL Private IP 를 찾지 못했다 (${INSTANCE})" >&2; exit 1; }

echo "[teardown] $(date '+%F %T %Z') 시작 — ${INSTANCE}, 계정 ${ADMIN}"
echo "  파드가 뜨면 'Password:' 가 안 보여도 비밀번호를 입력하고 Enter (kubectl attach 전에 프롬프트가 지나갈 수 있다)"
# slot 연결을 먼저 끊고 DROP (AWS 무응답이어도 멈추지 않는다, ADR-0020). 임시 파드는 끝나면 지워진다 (--rm)
kubectl -n "${NS}" run dr-sub-teardown --rm -it --restart=Never --image="${PG_IMAGE}" --command -- \
  psql "host=${HOST} port=5432 dbname=point user=${ADMIN} sslmode=require" -W -v ON_ERROR_STOP=1 \
    -c "ALTER SUBSCRIPTION dr_subscription DISABLE" \
    -c "ALTER SUBSCRIPTION dr_subscription SET (slot_name = NONE)" \
    -c "DROP SUBSCRIPTION dr_subscription" \
    -c "SELECT count(*) AS remaining_subscriptions FROM pg_subscription"
echo "[teardown] $(date '+%F %T %Z') 완료 — #279 에 시각·결과를 기록한다 (AGENTS §4.1 ③). RDS 의 slot dr_subscription 은 Failback 1단계에서 지운다"
