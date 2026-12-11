#!/usr/bin/env bash
# Cloud SQL 을 DR Primary 로 승격 — point-infra#279
# usage: promote-cloudsql.sh prepare | promote
#   DRILL=true  : prepare 가 클론을 만들어 그 인스턴스를 쓴다 (실 복제 유지). 단 드릴은 앱이 클론 IP 를 못 받는
#                 한계가 있다 (dr-drill-plan.md) → 앱 로그인 검증은 전체 훈련(DRILL=false)에서 한다.
#   DRILL=false : 실제 standby 인스턴스를 제자리 승격. 복제가 끊기므로 이후 Failback 필수 (dr-runbook §5).
#
# 설계 C (point-infra#279): 승격 SQL 은 상시 superuser 가 아니라 평시에도 LOGIN 인 point_migrator 로 실행한다.
#   migrator 의 최소 권한은 scripts/dr/promote-prep.sql 로 미리 1회 부여한다 (Cloud SQL 전용, 운영자 ③).
#
# Cloud SQL 은 Private IP(10.30.0.0/20) 전용 → GitHub runner 에서 psql 불가 (ADR-0020, dr-runbook §2).
#   prepare : runner 에서 gcloud API 만 사용 (GKE 생성 전)
#   promote : GKE 생성 후, 클러스터 안 일회성 Job(postgres 클라이언트)에서 Private IP 로 psql 실행
set -euo pipefail

PHASE="${1:?prepare | promote}"
INSTANCE="${CLOUDSQL_INSTANCE:-point-dr-pg}"   # 평시 standby 인스턴스 (terraform-ci.tf: point-dr-pg)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/_dr-lib.sh"                    # NS·MIGRATOR_SECRET·PG_IMAGE·dr_wait_job

case "$PHASE" in
  # ── prepare: runner 에서 gcloud API 만 (GKE 생성 전) ────────────────────────
  prepare)
    if [[ "${DRILL:-true}" == "true" ]]; then
      CLONE="${INSTANCE}-drill-$(date +%Y%m%d%H%M)"
      echo "[drill] clone ${INSTANCE} → ${CLONE} (실 복제는 원본에서 유지)"
      gcloud sql instances clone "${INSTANCE}" "${CLONE}"
      [[ -n "${GITHUB_ENV:-}" ]] && echo "CLOUDSQL_INSTANCE=${CLONE}" >> "$GITHUB_ENV"
      INSTANCE="${CLONE}"
    fi
    echo "[prepare] ${INSTANCE} 상태 확인"
    state="$(gcloud sql instances describe "${INSTANCE}" --format='value(state)')"
    echo "state=${state}"
    [[ "${state}" == "RUNNABLE" ]] || { echo "인스턴스가 RUNNABLE 이 아니다: ${state}" >&2; exit 1; }
    ;;

  # ── promote: 클러스터 안 일회성 Job 에서 Private IP 로 psql (GKE 생성 후) ────
  promote)
    # 드릴 가드: 클론은 앱/마이그레이션 Secret 과 연결되지 않아(Secret 은 실 standby IP) 승격 SQL 이 클론이 아닌
    #   실 standby 를 건드릴 위험이 있다 (dr-drill-plan.md). 드릴은 인프라 계층까지만 검증하고 승격은 건너뛴다.
    if [[ "${DRILL:-true}" == "true" ]]; then
      echo "[promote] DRILL=true — 실 standby 보호를 위해 승격 SQL 을 건너뛴다 (드릴은 인프라 계층만 검증)."
      exit 0
    fi
    echo "[promote] point_migrator 로 승격 SQL 실행 (클러스터 내부, ns=${NS})"
    dr_get_credentials
    dr_wait_namespace
    work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

    # (A) 구독 해제 — tolerant. migrator 가 소유자가 아니면(promote-prep.sql 폴백) 실패해도 넘어가고,
    #     운영자가 cloudsqlsuperuser 로 수동 teardown 한다 (Failback 1단계에서 어차피 RDS slot 정리).
    #     slot 연결을 먼저 끊고 DROP → RDS 미응답(실장애)/원본 slot 삭제(드릴) 방지 (ADR-0020).
    cat > "${work}/teardown.sql" <<'PSQL'
ALTER SUBSCRIPTION dr_subscription DISABLE;
ALTER SUBSCRIPTION dr_subscription SET (slot_name = NONE);
DROP SUBSCRIPTION dr_subscription;
PSQL

    # (B) 승격 본 작업 — strict. 앱 계정 LOGIN(평시 NOLOGIN) → 시퀀스 → 지갑 보정.
    #     point_migrator 는 평시에도 LOGIN(ADR-0025)이라 대상 아님. fix/reconcile 은 migrator 가 소유자라 수행 가능.
    {
      echo "ALTER ROLE user_service  LOGIN;"
      echo "ALTER ROLE point_command LOGIN;"
      echo "ALTER ROLE point_query   LOGIN;"
      cat "${SCRIPT_DIR}/fix-sequences.sql"
      cat "${SCRIPT_DIR}/reconcile-wallet.sql"
    } > "${work}/promote.sql"

    # SQL 을 ConfigMap 으로 올려 Pod 의 /sql 에 마운트
    kubectl -n "${NS}" create configmap dr-promote-sql \
      --from-file="${work}/teardown.sql" --from-file="${work}/promote.sql" \
      --dry-run=client -o yaml | kubectl -n "${NS}" apply -f -

    # 구독 해제 게이트 대기 시간 (운영자 수동 teardown). 안내를 runner 로그·Step Summary 에 먼저 남긴다
    SUB_WAIT="${DR_SUB_WAIT:-1200}"
    {
      echo "### ⏸ 구독 해제 대기 (최대 ${SUB_WAIT}초)"
      echo "migrator 는 구독을 해제할 수 없다 (Cloud SQL 42501, ADR-0029). 운영자가 지금 실행:"
      echo '`./scripts/dr/teardown-subscription.sh` (GKE 임시 파드, cloudsqlsuperuser — AGENTS §4.1 ③)'
    } | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

    kubectl -n "${NS}" delete job dr-promote --ignore-not-found
    kubectl -n "${NS}" apply -f - <<YAML
apiVersion: batch/v1
kind: Job
metadata: { name: dr-promote, namespace: ${NS} }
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
          env: [{ name: SUB_WAIT, value: "${SUB_WAIT}" }]
          command: ["sh","-ec"]
          args:
            - |
              HOST=\$(printf %s "\$DB_URL" | sed -E 's#.*//([^:/?]+).*#\1#')
              export PGPASSWORD="\$DB_PASSWORD" PGSSLMODE=require
              echo "[teardown] 구독 해제 시도 (Cloud SQL 은 migrator 가 구독 소유 불가 → 보통 실패, 폴백)"
              psql -h "\$HOST" -U "\$DB_USERNAME" -d point -f /sql/teardown.sql || echo "WARN: 구독 해제를 migrator 로 못 했다(예상) — 운영자가 cloudsqlsuperuser 로 수동 teardown (promote-prep.sql 폴백 참고). 실장애면 Failback 1단계에서 정리"
              # 게이트: 구독이 남아 있으면 승격하지 않는다 — AWS 복구 시 구독이 다시 붙어 승격된 DB 에 AWS 변경이 섞인다.
              #   운영자가 scripts/dr/teardown-subscription.sh(GKE 임시 파드, cloudsqlsuperuser)로 해제할 때까지 기다린다.
              #   pg_subscription 은 subconninfo 칸만 일반 계정에 막혀 있어 subname 조회는 migrator 로 된다.
              waited=0
              while :; do
                n=\$(psql -h "\$HOST" -U "\$DB_USERNAME" -d point -tAc "SELECT count(*) FROM pg_subscription WHERE subname = 'dr_subscription'" || echo err)
                [ "\$n" = "0" ] && break
                [ "\$waited" -ge "\$SUB_WAIT" ] && { echo "[gate] \${SUB_WAIT}초 동안 구독이 남아 있다 (count=\$n) → 승격 중단"; exit 1; }
                echo "[gate] dr_subscription 남아 있음 (count=\$n) — 운영자 teardown 대기 \${waited}s / \${SUB_WAIT}s"
                sleep 10; waited=\$((waited + 10))
              done
              echo "[gate] 구독 없음 확인 (\$(date -u +%FT%TZ))"
              echo "[promote] 계정 LOGIN · 시퀀스 · 지갑 보정"
              psql -h "\$HOST" -U "\$DB_USERNAME" -d point -v ON_ERROR_STOP=1 -f /sql/promote.sql
          volumeMounts: [{ name: sql, mountPath: /sql }]
      volumes: [{ name: sql, configMap: { name: dr-promote-sql } }]
YAML

    DR_JOB_TIMEOUT=$(( SUB_WAIT + 300 )) dr_wait_job dr-promote   # 게이트 대기 + 승격 SQL
    kubectl -n "${NS}" delete configmap dr-promote-sql --ignore-not-found
    echo "[promote] 완료"
    ;;

  *) echo "unknown phase: $PHASE (prepare | promote)" >&2; exit 2 ;;
esac
