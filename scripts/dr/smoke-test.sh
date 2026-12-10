#!/usr/bin/env bash
# 스모크 테스트: 로그인 → 잔액 조회 → 내역 조회, 이벤트 경로 503 확인 — point-infra#279 (dr-runbook §2, 10단계)
# BASE 는 GKE Gateway. DNS 전환 전(드릴·전체훈련)에는 Gateway 직접 주소를 DR_BASE_URL 로 준다.
# 경로는 point-backend/api/openapi.yaml 기준 (login → data.accessToken).
set -euo pipefail

BASE="${DR_BASE_URL:?DR_BASE_URL required}"
EMAIL="${SMOKE_EMAIL:?SMOKE_EMAIL required}"       # 복제된 DB 에 존재하는 테스트 계정 (GitHub Secret)
PW="${SMOKE_PASSWORD:?SMOKE_PASSWORD required}"

echo "[smoke] 로그인 ${BASE}"
# 자격증명이 ps/로그에 남지 않도록 JSON 은 jq 로 만들어 stdin 으로 넘긴다
TOKEN=$(jq -nc --arg e "$EMAIL" --arg p "$PW" '{email:$e,password:$p}' \
  | curl -sf -X POST "${BASE}/api/auth/login" -H 'Content-Type: application/json' --data-binary @- \
  | jq -r '.data.accessToken')
[[ -n "${TOKEN}" && "${TOKEN}" != "null" ]] || { echo "로그인 실패" >&2; exit 1; }

echo "[smoke] 잔액 조회"
curl -sf -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/balance" >/dev/null

echo "[smoke] 내역 조회"
curl -sf -H "Authorization: Bearer ${TOKEN}" "${BASE}/api/points/history" >/dev/null

echo "[smoke] 이벤트 경로 503 확인 (event-service 는 DR 제외, ADR-0004 → Gateway 가 /api/events/** 를 503)"
# openapi 에 /api/events/active 는 없다 → 실제 경로(/api/events/attendance)로 확인. DR 에서는 라우팅 전에 Gateway 가 503.
code=$(curl -s -o /dev/null -w '%{http_code}' "${BASE}/api/events/attendance")
[[ "${code}" == "503" ]] || { echo "이벤트 경로가 503 이 아니다: ${code}" >&2; exit 1; }

echo "[smoke] 통과 — 로그인·잔액·내역 OK, 이벤트 503 확인"
