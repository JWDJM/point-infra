#!/usr/bin/env bash
# 스모크 테스트: 외부 접속 대기 → 로그인 → 잔액 조회 → 내역 조회, 이벤트 경로 503 확인 — point-infra#279 (dr-runbook §2, 10단계)
# BASE 는 GKE Gateway. DNS 전환 전(드릴·전체훈련)에는 Gateway 직접 주소를 DR_BASE_URL 로 준다.
# 경로는 point-backend/api/openapi.yaml 기준 (login → data.accessToken).
set -euo pipefail

BASE="${DR_BASE_URL:?DR_BASE_URL required}"
EMAIL="${SMOKE_EMAIL:?SMOKE_EMAIL required}"       # 복제된 DB 에 존재하는 테스트 계정 (GitHub Secret)
PW="${SMOKE_PASSWORD:?SMOKE_PASSWORD required}"
WAIT_SECONDS="${SMOKE_WAIT_SECONDS:-600}"           # 외부 접속 대기 상한 (기본 10분)

# 0. 외부 접속 대기 — DNS 전환 직후에는 GCLB 라우팅·인증서 전파가 끝나지 않아
#    1~2분간 TLS 실패(curl 35) → 404 가 난다 (2026-12-11 전체 훈련 실측). /api/health 200 까지 기다린다.
echo "[smoke] 외부 접속 대기 ${BASE}/api/health (최대 ${WAIT_SECONDS}s)"
deadline=$(( $(date +%s) + WAIT_SECONDS ))
while :; do
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${BASE}/api/health" || true)
  [[ "${code}" == "200" ]] && { echo "[smoke] /api/health 200"; break; }
  if (( $(date +%s) >= deadline )); then
    echo "외부 접속 대기 시간 초과: /api/health 마지막 응답 ${code:-000} (000 = 연결·TLS 실패)" >&2
    exit 1
  fi
  echo "[smoke]   /api/health ${code:-000} — 15초 뒤 다시"
  sleep 15
done

# HTTP 코드를 남기고 2xx 가 아니면 실패한다 (이전에는 curl -sf + set -e 로 메시지 없이 종료됐다)
# usage: call <설명> <curl 인자...>  → 본문은 $BODY
call() {
  local what=$1; shift
  local out http
  out=$(curl -s -w '\n%{http_code}' "$@") || { echo "${what} 실패: 연결 오류 (curl exit $?)" >&2; exit 1; }
  http=${out##*$'\n'}
  BODY=${out%$'\n'*}
  [[ "${http}" =~ ^2 ]] || { echo "${what} 실패: HTTP ${http}" >&2; exit 1; }
  echo "[smoke]   ${what} HTTP ${http}"
}

echo "[smoke] 로그인"
# 자격증명이 ps/로그에 남지 않도록 JSON 은 jq 로 만들어 stdin 으로 넘긴다
#   (jq 실패가 set -e 로 잡히도록 먼저 만들고, here-string 으로 넘긴다)
LOGIN_JSON=$(jq -nc --arg e "$EMAIL" --arg p "$PW" '{email:$e,password:$p}')
call "로그인" -X POST "${BASE}/api/auth/login" -H 'Content-Type: application/json' --data-binary @- <<<"${LOGIN_JSON}"
unset LOGIN_JSON
TOKEN=$(jq -r '.data.accessToken' <<<"${BODY}")
[[ -n "${TOKEN}" && "${TOKEN}" != "null" ]] || { echo "로그인 실패: 응답에 accessToken 없음" >&2; exit 1; }

echo "[smoke] 잔액 조회"
call "잔액 조회" -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/balance"

echo "[smoke] 내역 조회"
call "내역 조회" -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/history"

echo "[smoke] 이벤트 경로 503 확인 (event-service 는 DR 제외, ADR-0004 → Gateway 가 /api/events/** 를 503)"
# openapi 에 /api/events/active 는 없다 → 실제 경로(/api/events/attendance)로 확인. DR 에서는 라우팅 전에 Gateway 가 503.
code=$(curl -s -o /dev/null -w '%{http_code}' "${BASE}/api/events/attendance")
[[ "${code}" == "503" ]] || { echo "이벤트 경로가 503 이 아니다: ${code}" >&2; exit 1; }

echo "[smoke] 통과 — 로그인·잔액·내역 OK, 이벤트 503 확인"
