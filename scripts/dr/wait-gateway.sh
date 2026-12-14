#!/usr/bin/env bash
# DNS 전환 전 GCP 로드밸런서(GKE Gateway) 준비 대기 — ADR-0030 (#508)
# 왜: DNS 를 먼저 GCP 로 돌리면 새 로드밸런서의 경로·인증서 전파(2026-12-14 실측 약 6분) 동안 사용자가 502·404 를 본다.
#     전환 전에 확인하면 그동안 사용자는 점검 페이지(Route 53 2단 Failover)를 보고, 전환 직후 바로 GCP 서비스를 본다.
# 방법: DNS 와 관계없이 도메인 이름 그대로 dr-ingress-ip 로 직접 요청한다 (curl --resolve, 인증서 검증 포함).
#       / 와 /api/health 가 모두 200 일 때 통과.
# env: DR_BASE_URL (예 https://<도메인>), DR_INGRESS_IP (기본: gcloud 로 dr-ingress-ip 조회), GATEWAY_WAIT_SECONDS (기본 900)
set -euo pipefail

BASE="${DR_BASE_URL:?DR_BASE_URL required}"
HOST="${BASE#https://}"; HOST="${HOST%%/*}"
IP="${DR_INGRESS_IP:-$(gcloud compute addresses describe dr-ingress-ip --global --format='value(address)')}"
[[ -n "$IP" ]] || { echo "dr-ingress-ip 를 알 수 없다 (DR_INGRESS_IP 로 지정)" >&2; exit 1; }
WAIT_SECONDS="${GATEWAY_WAIT_SECONDS:-900}"

echo "[gateway] ${HOST} → dr-ingress-ip 직접 확인 (/, /api/health 200, 최대 ${WAIT_SECONDS}s)"
deadline=$(( $(date +%s) + WAIT_SECONDS ))
while :; do
  root=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --resolve "${HOST}:443:${IP}" "https://${HOST}/" || true)
  health=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --resolve "${HOST}:443:${IP}" "https://${HOST}/api/health" || true)
  if [[ "$root" == "200" && "$health" == "200" ]]; then
    echo "[gateway] $(date '+%T %Z') 준비 완료 — / 200, /api/health 200"
    exit 0
  fi
  if (( $(date +%s) >= deadline )); then
    echo "로드밸런서 준비 시간 초과: / ${root:-000}, /api/health ${health:-000} (000 = 연결·TLS 실패). DNS 는 전환하지 않았다" >&2
    exit 1
  fi
  echo "[gateway]   / ${root:-000}, /api/health ${health:-000} — 15초 뒤 다시"
  sleep 15
done
