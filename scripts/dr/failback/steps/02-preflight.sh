# 2단계: 사전 점검 + RDS 옛 슬롯 삭제
. /fb/pod-lib.sh
psql "$CSA" -w -X -f /fb/sql/failback-preflight.sql > /fb/out/preflight-cloudsql.txt 2>&1 || fail "Cloud SQL 사전 점검 SQL"
psql "$RDSR" -w -X -f /fb/sql/failback-preflight.sql > /fb/out/preflight-rds.txt 2>&1 || fail "RDS 사전 점검 SQL"
[ "$(q "$CSA" "SHOW wal_level")" = logical ] || fail "Cloud SQL wal_level 이 logical 아님"
[ "$(q "$RDSR" "SHOW wal_level")" = logical ] || fail "RDS wal_level 이 logical 아님"
[ "$(q "$CSA" "SELECT count(*) FROM pg_subscription")" = 0 ] || fail "Cloud SQL 에 구독이 남아 있음 (Failover 7단계 구독 해제 확인)"
[ "$(q "$RDSA" "SELECT count(*) FROM pg_subscription")" = 0 ] || fail "RDS 에 구독이 있음 — 5단계가 이미 실행됐다 (① 를 다시 돌리지 않는다, FAIL 대응표 '5단계')"
[ "$(q "$RDSA" "SELECT pg_has_role(current_user,'point_migrator','SET')")" = t ] || fail "RDS 관리 계정에 point_migrator SET 권한 없음"
fk=$(q "$RDSA" "SELECT count(*) FROM pg_constraint WHERE contype='f' AND confrelid IN ('users.app_user'::regclass,'users.user_credential'::regclass,'asset.linked_account'::regclass,'point.point_wallet'::regclass,'point.point_ledger'::regclass,'point.refund_request'::regclass) AND conrelid NOT IN ('users.app_user'::regclass,'users.user_credential'::regclass,'users.refresh_token'::regclass,'asset.linked_account'::regclass,'point.point_wallet'::regclass,'point.point_ledger'::regclass,'point.refund_request'::regclass)")
[ "$fk" = 0 ] || fail "TRUNCATE 목록 밖 테이블의 외래 키 ${fk}개"
other=$(q "$RDSR" "SELECT count(*) FROM pg_replication_slots WHERE slot_name <> 'dr_subscription'")
[ "$other" = 0 ] || fail "RDS 에 예상 밖 슬롯 ${other}개"
st=$(q "$RDSR" "SELECT active FROM pg_replication_slots WHERE slot_name='dr_subscription'")
case "$st" in
  t) fail "RDS 슬롯 dr_subscription 이 사용 중(active=t)";;
  f) q "$RDSR" "SELECT pg_drop_replication_slot('dr_subscription')" >/dev/null || fail "RDS 슬롯 삭제"; echo "  RDS 옛 슬롯 dr_subscription 삭제";;
  *) echo "  RDS 옛 슬롯 없음 (이미 삭제됨)";;
esac
[ "$(q "$RDSR" "SELECT count(*) FROM pg_replication_slots")" = 0 ] || fail "RDS 슬롯이 0 이 아님"
echo "✅ PASS 2단계: 양쪽 logical · Cloud SQL 구독 없음 · RDS 관리 계정 권한 · 외래 키 이상 없음 · RDS 슬롯 0"
