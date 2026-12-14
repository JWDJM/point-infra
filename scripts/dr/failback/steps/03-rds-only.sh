# 3단계: RDS 에만 있는 데이터 확인 (기준 시각 = Cloud SQL heartbeat = 마지막 복제 시각)
. /fb/pod-lib.sh
SINCE=$(q "$CSA" "SELECT ts FROM public.dr_heartbeat WHERE id = 1"); [ -n "$SINCE" ] || fail "기준 시각 조회"
echo "$SINCE" > /fb/out/since
echo "  기준 시각(last_replicated_at) = $(q "$CSA" "SELECT to_char(ts AT TIME ZONE 'Asia/Seoul','YYYY-MM-DD HH24:MI:SS') FROM public.dr_heartbeat WHERE id = 1") KST"
psql "$RDSR" -w -X -v since="$SINCE" -f /fb/sql/verify-consistency.sql -o /fb/out/before-rds.txt >/dev/null || fail "RDS 비교 파일"
psql "$CSA" -w -X -v since="$SINCE" -f /fb/sql/verify-consistency.sql -o /fb/out/before-cloudsql.txt >/dev/null || fail "Cloud SQL 비교 파일"
CNT="SELECT (SELECT count(*) FROM point.point_ledger WHERE created_at >= '$SINCE') || '/' || (SELECT count(*) FROM users.app_user WHERE created_at >= '$SINCE')"
r=$(q "$RDSR" "$CNT"); c=$(q "$CSA" "$CNT")
echo "  기준 시각 이후 원장/가입 — RDS: $r  /  Cloud SQL(DR 기간): $c"
[ "$r" = "0/0" ] || fail "RDS 에만 있는 데이터가 있음 ($r)"
echo "✅ PASS 3단계: RDS 에만 있는 데이터 0건"
