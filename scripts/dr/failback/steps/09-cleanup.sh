# 9단계: RDS 역방향 구독 삭제 + 시퀀스·지갑 보정 → Cloud SQL 역방향 발행·계정 삭제
. /fb/pod-lib.sh
psql "$RDSA" -w -X -v ON_ERROR_STOP=1 -c "DROP SUBSCRIPTION dr_reverse_subscription" -c "SET ROLE point_migrator" -f /fb/sql/fix-sequences.sql -f /fb/sql/reconcile-wallet.sql > /fb/out/rds-fix.txt 2>&1 || { cat /fb/out/rds-fix.txt; fail "9단계 RDS 정리"; }
[ "$(q "$CSA" "SELECT count(*) FROM pg_replication_slots")" = 0 ] || fail "Cloud SQL 에 슬롯이 남아 있음"
psql "$CSA" -w -X -v ON_ERROR_STOP=1 -c "SET ROLE point_migrator" -c "DROP PUBLICATION IF EXISTS dr_reverse_publication" \
  -c "REVOKE SELECT ON users.app_user, users.user_credential, asset.linked_account, point.point_wallet, point.point_ledger, point.refund_request FROM dr_reverse_replicator" \
  -c "REVOKE USAGE ON SCHEMA users, asset, point FROM dr_reverse_replicator" -c "RESET ROLE" -c "DROP ROLE IF EXISTS dr_reverse_replicator" > /fb/out/cloudsql-cleanup.txt 2>&1 || { cat /fb/out/cloudsql-cleanup.txt; fail "9단계 Cloud SQL 정리"; }
[ "$(q "$RDSA" "SELECT count(*) FROM pg_subscription")" = 0 ] || fail "RDS 구독이 남아 있음"
[ "$(q "$CSA" "SELECT count(*) FROM pg_roles WHERE rolname='dr_reverse_replicator'")" = 0 ] || fail "역방향 계정이 남아 있음"
rm -f ~/.pw_rev
echo "✅ PASS 9단계: RDS 구독 0 · 시퀀스·지갑 보정 · Cloud SQL 발행·역방향 계정 삭제"
