#!/usr/bin/env bash
# usage: switch-dns.sh to-gcp | to-aws
# DR DNS 전환 — ADR-0016 ① (#279)
#   Route 53 Primary(prod → AWS ALB)의 헬스체크는 GCP 공개 깃발 객체를 읽는다 ("aws" 면 정상).
#   이 스크립트는 깃발 내용만 바꾼다 (gcloud) → 헬스체크 실패(30초 × 3) → Secondary(GCP dr-ingress-ip) 응답.
#   AWS API 를 부르지 않는다 (ADR-0010). gcloud 인증은 호출자(dr-failover.yml)가 해 둔 전제.
#   전제: global/aws/dns 의 dr_dns_failover_enabled = true (Failover 레코드가 있어야 깃발이 의미가 있다)
#
# 전환이 실제로 보일 때까지 기다린다 — 기다리지 않으면 다음 스모크 테스트가 아직 AWS 로 가서 "가짜 통과" 한다.
#   DR_DOMAIN       기본 alliwant.store
#   DR_INGRESS_IP   기본: gcloud 로 dr-ingress-ip 조회
#   DR_DNS_TIMEOUT  기본 600초
#   DNS 조회는 dig(@DR_DNS_RESOLVER). dig 가 없으면 dns.google DoH 로 대신한다
set -euo pipefail

TARGET="${1:?usage: switch-dns.sh to-gcp | to-aws}"
BUCKET="${DR_FLAG_BUCKET:-point-platform-dr-dns-flag}"
OBJECT="dr-flag"
DOMAIN="${DR_DOMAIN:-alliwant.store}"
RESOLVER="${DR_DNS_RESOLVER:-8.8.8.8}"
TIMEOUT="${DR_DNS_TIMEOUT:-600}"

case "$TARGET" in
  to-gcp) VALUE="gcp" ;;
  to-aws) VALUE="aws" ;;
  *) echo "usage: switch-dns.sh to-gcp | to-aws" >&2; exit 2 ;;
esac

# 1) 깃발 바꾸기 (no-store — 캐시 때문에 헬스체커가 이전 값을 읽지 않게)
printf '%s' "$VALUE" | gcloud storage cp - "gs://${BUCKET}/${OBJECT}" \
  --content-type=text/plain --cache-control=no-store

# 2) 헬스체커가 보는 공개 URL 로 다시 읽어 확인
got=$(curl -sf "https://storage.googleapis.com/${BUCKET}/${OBJECT}")
[[ "$got" == "$VALUE" ]] || { echo "깃발 확인 실패: 기대 ${VALUE}, 읽은 값 '${got}'" >&2; exit 1; }
echo "[switch-dns] 깃발 = ${VALUE} ($(date '+%F %T %Z'))"

# 3) DNS 가 실제로 바뀔 때까지 대기
DR_IP="${DR_INGRESS_IP:-$(gcloud compute addresses describe dr-ingress-ip --global --format='value(address)')}"
[[ -n "$DR_IP" ]] || { echo "dr-ingress-ip 를 알 수 없다 (DR_INGRESS_IP 로 지정)" >&2; exit 1; }

# A 레코드 조회 — dig 가 없는 로컬(Windows Git Bash 등)은 Google 공개 DNS 의 DoH(JSON)로 같은 질의를 한다
resolve_a() {
  if command -v dig >/dev/null 2>&1; then
    dig +short "@${RESOLVER}" "$DOMAIN" A
  else
    curl -s --max-time 10 "https://dns.google/resolve?name=${DOMAIN}&type=A" \
      | grep -oE '"data":"[0-9.]+"' | cut -d'"' -f4 || true
  fi
}

deadline=$(( $(date +%s) + TIMEOUT ))
while :; do
  ips=$(resolve_a | sort | tr '\n' ' ')
  if [[ "$TARGET" == "to-gcp" && " $ips" == *" ${DR_IP} "* ]]; then break; fi
  if [[ "$TARGET" == "to-aws" && -n "${ips// /}" && " $ips" != *" ${DR_IP} "* ]]; then break; fi
  if [[ $(date +%s) -ge $deadline ]]; then
    echo "DNS 전환 대기 타임아웃 (${TIMEOUT}s) — 현재 ${DOMAIN} = ${ips:-없음} (DR ${DR_IP}). Route 53 헬스체크 point-dr-dns-flag 상태·Failover 레코드 확인" >&2
    exit 1
  fi
  echo "[switch-dns] 대기: ${DOMAIN} = ${ips:-없음} (@${RESOLVER})"
  sleep 15
done
echo "[switch-dns] 전환 완료: ${DOMAIN} = ${ips}(@${RESOLVER}) $(date '+%F %T %Z')" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
