# 7단계: Cloud SQL 쓰기 중단 (앱 계정 NOLOGIN·접속 종료) + 남은 변경이 RDS 로 넘어갈 때까지 대기
. /fb/pod-lib.sh
q "$CSA" "ALTER ROLE user_service NOLOGIN" >/dev/null && q "$CSA" "ALTER ROLE point_command NOLOGIN" >/dev/null || fail "앱 계정 잠금"
echo "  ⏸ 쓰기 중단 시각 = $(q "$CSA" "SELECT to_char(now() AT TIME ZONE 'Asia/Seoul','YYYY-MM-DD HH24:MI:SS')") KST"
i=0; while :; do
  q "$CSA" "SELECT count(pg_terminate_backend(pid)) FROM pg_stat_activity WHERE usename IN ('user_service','point_command')" >/dev/null
  rem=$(q "$CSA" "SELECT count(*) FROM pg_stat_activity WHERE usename IN ('user_service','point_command')")
  s=$(q "$CSA" "SELECT active || ' ' || pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)::bigint FROM pg_replication_slots WHERE slot_name='dr_reverse_subscription'")
  act=${s%% *}; lag=${s#* }
  echo "  $(kst) 남은 앱 접속 $rem · 역방향 슬롯 active=$act · 남은 변경 ${lag} bytes"
  [ "$rem" = 0 ] && [ "$act" = true ] && [ "$lag" -le 65536 ] && break
  i=$((i+1)); [ $i -ge 24 ] && fail "2분 안에 동기화가 끝나지 않음"; sleep 5
done
echo "✅ PASS 7단계: Cloud SQL 쓰기 중단 + 남은 변경 동기화 완료"
