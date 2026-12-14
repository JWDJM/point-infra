# 12단계: 정방향 복제 재구성 (RDS → Cloud SQL) — Cloud SQL 비우기 + cdc/subscription.sql + promote-prep.sql
. /fb/pod-lib.sh
[ "$(q "$RDSR" "SELECT count(*) FROM pg_replication_slots")" = 0 ] || fail "RDS 슬롯이 0 이 아님"
[ "$(q "$CSA" "SELECT count(*) FROM pg_subscription")" = 0 ] || fail "Cloud SQL 에 구독이 있음"
psql "$CSA" -w -X -v ON_ERROR_STOP=1 -v rds_host="$RDS_HOST" \
  -c "ALTER ROLE user_service NOLOGIN" -c "ALTER ROLE point_command NOLOGIN" -c "ALTER ROLE point_query NOLOGIN" \
  -c "TRUNCATE users.app_user, users.user_credential, users.refresh_token, asset.linked_account, point.point_wallet, point.point_ledger, point.refund_request, public.dr_heartbeat" \
  -c "\prompt 'dr_replicator: ' pw" \
  -c "\set rds_conninfo 'host=' :rds_host ' port=5432 dbname=point user=dr_replicator sslmode=require password=' :pw" \
  -f /fb/sql/subscription.sql -c "\unset pw" -c "\unset rds_conninfo" -f /fb/sql/promote-prep.sql < ~/.pw_rep > /fb/out/resubscribe.txt 2>&1 || { cat /fb/out/resubscribe.txt; fail "재구독 — 다시 실행하지 말 것 (FAIL 대응표 '12단계')"; }
echo "  재구독 시각 = $(q "$CSA" "SELECT to_char(now() AT TIME ZONE 'Asia/Seoul','YYYY-MM-DD HH24:MI:SS')") KST"
i=0; while :; do
  n=$(q "$CSA" "SELECT count(*) FILTER (WHERE srsubstate='r') || '/' || count(*) FROM pg_subscription_rel")
  echo "  $(kst) 복사 완료 테이블 $n"; [ "$n" = "7/7" ] && break
  i=$((i+1)); [ $i -ge 60 ] && fail "5분 안에 초기 복사가 끝나지 않음"; sleep 5
done
[ "$(q "$CSA" "SELECT count(*) FROM pg_roles WHERE rolname IN ('user_service','point_command','point_query') AND NOT rolcanlogin")" = 3 ] || fail "Cloud SQL 앱 계정 3개가 잠금 상태가 아님"
echo "  heartbeat 지연 = $(q "$CSA" "SELECT now() - ts FROM public.dr_heartbeat WHERE id = 1")"
i=0; while :; do
  a=$(fp "$RDSR"); b=$(fp "$CSA")
  [ -n "$a" ] && [ "$a" = "$b" ] && break
  i=$((i+1)); [ $i -ge 6 ] && { echo "  RDS       : $a"; echo "  Cloud SQL : $b"; fail "6개 테이블 지문 불일치"; }; sleep 5
done
echo "✅ PASS 12단계: 정방향 재구독 7/7 · Cloud SQL 앱 계정 3개 잠금 · 6개 테이블 지문 일치"
