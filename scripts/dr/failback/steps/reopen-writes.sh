# 비상용: Failback 을 멈추고 GCP 서비스 쓰기를 다시 연다 (7단계에서 잠근 앱 계정 로그인 복구)
#   DNS 는 아직 GCP 이므로 서비스는 GCP 에서 그대로 계속된다. 나머지 정리는 FAIL 대응표를 따른다
. /fb/pod-lib.sh
q "$CSA" "ALTER ROLE user_service LOGIN" >/dev/null && q "$CSA" "ALTER ROLE point_command LOGIN" >/dev/null || fail "앱 계정 로그인 복구"
[ "$(q "$CSA" "SELECT count(*) FROM pg_roles WHERE rolname IN ('user_service','point_command') AND rolcanlogin")" = 2 ] || fail "앱 계정 로그인 확인"
echo "✅ PASS 쓰기 재개: Cloud SQL user_service·point_command 로그인 복구 (서비스는 GCP 에서 계속)"
