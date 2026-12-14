# 5·6단계: RDS 대상 테이블 초기화 + 역방향 구독 (cdc/reverse-subscription.sql) + 초기 복사 대기
#   ⚠️ 여기부터 10단계(DNS)까지 멈추지 않는다 — 워크플로 ② job 이 한 번에 실행한다
. /fb/pod-lib.sh
psql "$RDSA" -w -X -v ON_ERROR_STOP=1 -v cs_host="$CS_HOST" -f /fb/sql/reverse-subscription.sql < ~/.pw_rev || fail "역방향 구독 — 다시 실행하지 말 것 (FAIL 대응표 '5단계')"
i=0; while :; do
  n=$(q "$RDSA" "SELECT count(*) FILTER (WHERE srsubstate='r') || '/' || count(*) FROM pg_subscription_rel")
  echo "  $(kst) 복사 완료 테이블 $n"; [ "$n" = "6/6" ] && break
  i=$((i+1)); [ $i -ge 60 ] && fail "5분 안에 초기 복사가 끝나지 않음"; sleep 5
done
echo "✅ PASS 5·6단계: RDS 초기화 + 역방향 구독 + 초기 복사 6/6"
