#!/usr/bin/env bash
# Failback 10단계 뒤 AWS 스모크 테스트: 로그인 → 잔액 → 내역 (ADR-0031, point-infra#543, #553)
#   AWS 공용 작업 서버에서 run.sh smoke 가 실행한다 — GitHub runner 에서 실행하지 않는다.
#   prod ALB 보안그룹 443 은 허용 IP(팀·prod NAT·외부 감시)만 받아 runner IP 는 연결이 막힌다 (2026-12-15 훈련, #553).
#   작업 서버는 prod NAT 주소로 나가므로 허용 목록 안이다.
#   scripts/dr/smoke-test.sh 는 Failover(GCP) 전용이라(이벤트 경로 503 확인) 건드리지 않고 따로 둔다.
#
# 스모크 계정은 Secrets Manager (기본 point-prod/dr-smoke, 키 email·password) 에서 읽어 curl 의 stdin 으로만 넘긴다
#   — 명령줄·환경 변수·로그에 남기지 않는다. 이 스크립트는 set -x 를 쓰지 않는다
set -euo pipefail

DOMAIN="${DR_DOMAIN:-alliwant.store}"
SECRET_SMOKE="${SECRET_SMOKE:-point-prod/dr-smoke}"
WAIT_SECONDS="${SMOKE_WAIT_SECONDS:-300}"
BASE="${DR_BASE_URL:-https://${DOMAIN}}"   # 테스트용 덮어쓰기만 — 운영은 기본값

fail() { echo "❌ FAIL: AWS 스모크 — $* — dr-runbook §5-1 'FAIL 대응표'"; exit 1; }

# 작업 서버 DNS(VPC 리졸버, DNS Firewall 허용 목록에 도메인 있음)로 푼다 — 주소를 로그에 남긴다
ip=$(getent hosts "$DOMAIN" | awk 'NR==1{print $1}')
[[ -n "$ip" ]] || fail "${DOMAIN} 주소 조회 실패"
echo "[smoke-aws] ${DOMAIN} → ${ip}"

login_body() {   # 스모크 계정 → 로그인 JSON (stdout 으로만, 변수에 담지 않는다)
  aws secretsmanager get-secret-value --secret-id "$SECRET_SMOKE" --query SecretString --output text \
    | jq -c '{email: .email, password: .password}'
}
aws secretsmanager describe-secret --secret-id "$SECRET_SMOKE" >/dev/null 2>&1 \
  || fail "Secrets Manager ${SECRET_SMOKE} 가 없다 (사전 준비 5)"
login_body | jq -e '(.email|type=="string" and length>0) and (.password|type=="string" and length>0)' >/dev/null \
  || fail "Secrets Manager ${SECRET_SMOKE} 에 email·password 값이 없다 (사전 준비 5)"

call() {   # <설명> <curl 인자...> → 본문은 $BODY
  local what=$1; shift
  local out http
  out=$(curl -s --max-time 15 -w '\n%{http_code}' "$@") || { echo "[smoke-aws]   ${what} 실패: 연결 오류" >&2; return 1; }
  http=${out##*$'\n'}; BODY=${out%$'\n'*}
  [[ "$http" =~ ^2 ]] || { echo "[smoke-aws]   ${what} 실패: HTTP ${http}" >&2; return 1; }
  echo "[smoke-aws]   ${what} HTTP ${http}"
}

# 로그인은 AWS 앱이 RDS 로 새 연결을 맺기까지 잠시 실패할 수 있어 재시도한다
deadline=$(( $(date +%s) + WAIT_SECONDS ))
# 파이프(login_body | call)로 넘기면 call 이 하위 셸에서 돌아 $BODY 가 사라진다 — 입력 리다이렉션으로 넘긴다
until call "로그인" -X POST "${BASE}/api/auth/login" -H 'Content-Type: application/json' --data-binary @- < <(login_body); do
  (( $(date +%s) < deadline )) || fail "로그인 대기 시간 초과 (${WAIT_SECONDS}초)"
  sleep 15
done
TOKEN=$(jq -r '.data.accessToken' <<<"$BODY")
[[ -n "$TOKEN" && "$TOKEN" != null ]] || fail "로그인 응답에 accessToken 없음"
call "잔액 조회" -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/balance" || fail "잔액 조회"
call "내역 조회" -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/history" || fail "내역 조회"
unset TOKEN BODY
echo "✅ PASS AWS 스모크: 로그인·잔액·내역 OK (작업 서버 → ${ip})"
