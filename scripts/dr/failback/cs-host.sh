#!/usr/bin/env bash
# Cloud SQL(standby) 사설 IP 를 조회해 GITHUB_ENV 의 CS_HOST 로 넘긴다 — 공개 레포 로그에 남지 않게 가린다 (point-infra#543)
set -euo pipefail
ip=$(gcloud sql instances describe "${CLOUDSQL_INSTANCE:-point-dr-pg}" --format=json \
  | jq -r '.ipAddresses[] | select(.type == "PRIVATE") | .ipAddress')
[ -n "$ip" ] || { echo "::error::Cloud SQL 사설 IP 조회 실패"; exit 1; }
echo "::add-mask::$ip"
echo "CS_HOST=$ip" >> "$GITHUB_ENV"
