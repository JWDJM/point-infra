#!/usr/bin/env bash
# Failback 10단계 뒤 AWS 스모크 테스트: 로그인 → 잔액 → 내역 (ADR-0031, point-infra#543)
#   scripts/dr/smoke-test.sh 는 Failover(GCP) 전용이라(이벤트 경로 503 확인) 건드리지 않고 따로 둔다
#   runner 의 DNS 캐시가 아직 GCP 를 가리킬 수 있어, 공개 DNS(dns.google)로 푼 AWS 주소로 직접 접속한다
set -euo pipefail

DOMAIN="${DR_DOMAIN:-alliwant.store}"
EMAIL="${SMOKE_EMAIL:?SMOKE_EMAIL required}"
PW="${SMOKE_PASSWORD:?SMOKE_PASSWORD required}"
WAIT_SECONDS="${SMOKE_WAIT_SECONDS:-300}"

ip=$(curl -s --max-time 10 "https://dns.google/resolve?name=${DOMAIN}&type=A" | jq -r '[.Answer[]? | select(.type == 1) | .data][0] // empty')
[[ -n "$ip" ]] || { echo "${DOMAIN} 주소 조회 실패" >&2; exit 1; }
BASE="https://${DOMAIN}"
R=(--resolve "${DOMAIN}:443:${ip}")
echo "[smoke-aws] ${DOMAIN} → ${ip}"

call() {   # <설명> <curl 인자...> → 본문은 $BODY
  local what=$1; shift
  local out http
  out=$(curl -s "${R[@]}" -w '\n%{http_code}' "$@") || { echo "${what} 실패: 연결 오류" >&2; return 1; }
  http=${out##*$'\n'}; BODY=${out%$'\n'*}
  [[ "$http" =~ ^2 ]] || { echo "${what} 실패: HTTP ${http}" >&2; return 1; }
  echo "[smoke-aws]   ${what} HTTP ${http}"
}

# 로그인은 AWS 앱이 RDS 로 새 연결을 맺기까지 잠시 실패할 수 있어 재시도한다
deadline=$(( $(date +%s) + WAIT_SECONDS ))
LOGIN_JSON=$(jq -nc --arg e "$EMAIL" --arg p "$PW" '{email:$e,password:$p}')
until call "로그인" -X POST "${BASE}/api/auth/login" -H 'Content-Type: application/json' --data-binary @- <<<"$LOGIN_JSON"; do
  (( $(date +%s) < deadline )) || { echo "로그인 대기 시간 초과" >&2; exit 1; }
  sleep 15
done
unset LOGIN_JSON
TOKEN=$(jq -r '.data.accessToken' <<<"$BODY")
[[ -n "$TOKEN" && "$TOKEN" != null ]] || { echo "로그인 실패: accessToken 없음" >&2; exit 1; }
call "잔액 조회" -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/balance"
call "내역 조회" -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/history"
echo "[smoke-aws] 통과 — AWS 에서 로그인·잔액·내역 OK"
