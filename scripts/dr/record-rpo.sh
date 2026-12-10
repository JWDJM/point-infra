#!/usr/bin/env bash
# 마지막 복제 시각 / 마지막 원장 시각 기록 (RPO 근거) — point-infra#279
# Cloud SQL 은 Private IP 전용 → GKE 생성 후 클러스터 내부 일회성 Job 에서 실행 (dr-runbook §2, 6단계)
#
# 주의: now() - ts 는 "장애 후 경과 시간" 이지 RPO 가 아니다. 복제 지연은 평시·드릴 지표로만 쓰고,
#   실제 RPO = (Main 중단 시각, AWS 기록으로 사후 확정) − last_replicated_at (dr-runbook §2 주석).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/_dr-lib.sh"   # NS·MIGRATOR_SECRET·PG_IMAGE·dr_wait_job

dr_get_credentials
dr_wait_namespace
echo "[rpo] 마지막 복제·원장 시각 조회 (읽기 전용, ns=${NS})"
kubectl -n "${NS}" delete job dr-rpo --ignore-not-found
kubectl -n "${NS}" apply -f - <<YAML
apiVersion: batch/v1
kind: Job
metadata: { name: dr-rpo, namespace: ${NS} }
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 300
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: psql
          image: ${PG_IMAGE}
          envFrom: [{ secretRef: { name: ${MIGRATOR_SECRET} } }]
          command: ["sh","-ec"]
          args:
            - |
              HOST=\$(printf %s "\$DB_URL" | sed -E 's#.*//([^:/?]+).*#\1#')
              export PGPASSWORD="\$DB_PASSWORD" PGSSLMODE=require
              psql -h "\$HOST" -U "\$DB_USERNAME" -d point \
                -c "SELECT ts AS last_replicated_at FROM public.dr_heartbeat" \
                -c "SELECT max(created_at) AS last_ledger_at FROM point.point_ledger"
YAML

dr_wait_job dr-rpo
