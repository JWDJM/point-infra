# 비밀번호 3개 로그인 확인 (run.sh 가 Secrets Manager 값으로 ~/.pgpass 를 만든 직후)
. /fb/pod-lib.sh
ok=0
for t in "CSA:Cloud SQL postgres" "RDSA:RDS 관리 계정" "RDSR:RDS dr_replicator"; do
  v=${t%%:*}; name=${t#*:}; eval c=\"\$$v\"
  if q "$c" "SELECT 1" >/dev/null 2>&1; then echo "  $name 로그인 OK"; ok=$((ok+1)); else echo "  $name 로그인 실패"; fi
done
[ $ok = 3 ] || fail "로그인 실패 — Secrets Manager 값 확인 (FAIL 대응표 '로그인')"
# 12단계 psql \set 에 그대로 들어가므로 공백·따옴표·역슬래시가 있으면 안 된다
[ "$(tr -d "\047\134 " < ~/.pw_rep)" = "$(cat ~/.pw_rep)" ] || fail "dr_replicator 비밀번호에 공백·따옴표·역슬래시가 있음"
echo "✅ PASS 접속 준비: 비밀번호 3개 로그인 확인"
