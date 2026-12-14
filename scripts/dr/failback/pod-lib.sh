# Failback 임시 파드(dr-failback) 안에서 각 단계 스크립트가 source 하는 공통 정의 — ADR-0031, point-infra#543
# 접속 주소는 run.sh 가 /fb/env 에 써 둔다 (레포에 주소를 두지 않는다). 비밀번호는 ~/.pgpass (run.sh 가 Secrets Manager 에서 넣음)
# shellcheck shell=sh
. /fb/env   # CS_HOST · RDS_HOST · RDS_ADMIN

CS="host=${CS_HOST} port=5432 dbname=point sslmode=require"
RDS="host=${RDS_HOST} port=5432 dbname=point sslmode=require"
CSA="$CS user=postgres"            # Cloud SQL 관리 계정
RDSA="$RDS user=${RDS_ADMIN}"      # RDS 관리 계정 (RDS 마스터)
RDSR="$RDS user=dr_replicator"     # RDS 복제 계정 (조회·슬롯)

fail() { echo "❌ FAIL: $*  — 여기서 멈춘다. docs/06-disaster-recovery/dr-runbook.md §5-1 'FAIL 대응표' 를 본다"; exit 1; }
q() { psql "$1" -w -X -At -v ON_ERROR_STOP=1 -c "$2"; }
kst() { TZ=KST-9 date +%T; }

# 6개 테이블 지문: 행 수 + 행 전체 md5 합 (refresh_token·heartbeat 제외 — 역방향 발행 대상과 같다)
FP="SET TIME ZONE 'UTC'; SELECT string_agg(f, ' ' ORDER BY f) FROM (
 SELECT 'app_user:'||count(*)||':'||coalesce(sum(('x'||substr(md5(t::text),1,8))::bit(32)::bigint),0) f FROM users.app_user t UNION ALL
 SELECT 'user_credential:'||count(*)||':'||coalesce(sum(('x'||substr(md5(t::text),1,8))::bit(32)::bigint),0) FROM users.user_credential t UNION ALL
 SELECT 'linked_account:'||count(*)||':'||coalesce(sum(('x'||substr(md5(t::text),1,8))::bit(32)::bigint),0) FROM asset.linked_account t UNION ALL
 SELECT 'point_wallet:'||count(*)||':'||coalesce(sum(('x'||substr(md5(t::text),1,8))::bit(32)::bigint),0) FROM point.point_wallet t UNION ALL
 SELECT 'point_ledger:'||count(*)||':'||coalesce(sum(('x'||substr(md5(t::text),1,8))::bit(32)::bigint),0) FROM point.point_ledger t UNION ALL
 SELECT 'refund_request:'||count(*)||':'||coalesce(sum(('x'||substr(md5(t::text),1,8))::bit(32)::bigint),0) FROM point.refund_request t) x"
fp() { psql "$1" -w -X -At -v ON_ERROR_STOP=1 -c "$FP" | tail -1; }
