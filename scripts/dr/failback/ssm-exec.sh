#!/usr/bin/env bash
# GitHub Actions runner → SSM Run Command → AWS 공용 작업 서버에서 run.sh <stage> 실행 (ADR-0031, point-infra#543)
#   usage: ssm-exec.sh <check|return|smoke|resubscribe|cleanup|reopen>
#   필요: AWS 자격 증명(gha-dr-failback), CS_HOST, GITHUB_REPOSITORY, GITHUB_SHA
#   서버는 이 실행과 같은 커밋(GITHUB_SHA)의 레포를 받아 run.sh 를 실행한다 — 검증된 스크립트·SQL 만 쓴다
set -euo pipefail

STAGE="${1:?usage: ssm-exec.sh <stage>}"
: "${CS_HOST:?CS_HOST 필요}" "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}"
SERVER_TAG="${OPS_SERVER_NAME:-point-prod-ops-terraform}"
TIMEOUT="${SSM_TIMEOUT:-2400}"   # 서버 쪽 실행 상한(초)
# 전달 상한(초): 이 시간 안에 서버가 명령을 받아 시작하지 않으면 SSM 이 TimedOut 으로 끝내고, 뒤늦게 실행하지 않는다.
#   2026-12-15 훈련: FIS 뒤 서버의 SSM 명령 통로가 다시 붙지 않아 명령이 15분 Pending/Delayed 로 멈췄고,
#   실행을 취소한 뒤 밀린 명령이 늦게 실행됐다 (#553)
DELIVERY_TIMEOUT="${SSM_DELIVERY_TIMEOUT:-300}"

iid=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=${SERVER_TAG}" "Name=instance-state-name,Values=running" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
[ -n "$iid" ] && [ "$(wc -w <<<"$iid")" = 1 ] || { echo "::error::작업 서버(${SERVER_TAG}) 실행 중 1대를 찾지 못함: '${iid}'"; exit 1; }

params=$(jq -nc --arg repo "$GITHUB_REPOSITORY" --arg sha "$GITHUB_SHA" --arg stage "$STAGE" --arg cs "$CS_HOST" --arg t "$TIMEOUT" '{
  executionTimeout: [$t],
  commands: [
    "set -euo pipefail",
    "d=$(mktemp -d); trap \"rm -rf $d\" EXIT",
    ("curl -fsSL https://codeload.github.com/" + $repo + "/tar.gz/" + $sha + " | tar -xz -C \"$d\" --strip-components=1"),
    ("CS_HOST=" + $cs + " bash \"$d/scripts/dr/failback/run.sh\" " + $stage + " 2>&1")
  ]}')

cmd=$(aws ssm send-command --instance-ids "$iid" --document-name AWS-RunShellScript \
  --comment "dr-failback ${STAGE} ${GITHUB_SHA:0:7}" --parameters "$params" --timeout-seconds "$DELIVERY_TIMEOUT" \
  --query Command.CommandId --output text)
echo "[ssm] ${STAGE} 실행 (command ${cmd})"

status=Pending
started=no
deadline=$(( $(date +%s) + TIMEOUT + 120 ))
while :; do
  sleep 10
  status=$(aws ssm get-command-invocation --command-id "$cmd" --instance-id "$iid" --query Status --output text 2>/dev/null || echo Pending)
  case "$status" in
    InProgress) started=yes ;;
    Pending|Delayed) ;;
    *) break ;;
  esac
  [ "$(date +%s)" -lt "$deadline" ] || { echo "::error::SSM 응답 대기 시간 초과"; break; }
done

# 출력(앞 24,000자까지 — 단계 스크립트는 요약만 출력한다)
aws ssm get-command-invocation --command-id "$cmd" --instance-id "$iid" --query StandardOutputContent --output text
echo "[ssm] 결과: ${status}"
if [ "$status" = TimedOut ] && [ "$started" = no ]; then
  echo "❌ FAIL: 작업 서버가 ${DELIVERY_TIMEOUT}초 안에 명령을 받지 못했다 (SSM 명령 통로 끊김 — FIS 직후 등). 서버에서는 아무것도 실행되지 않았다"
  echo "::error::작업 서버 SSM 연결 없음 — EC2 콘솔에서 작업 서버를 재부팅하고 'aws ssm start-session' 접속을 확인한 뒤 이 job 을 다시 실행 (dr-runbook §5-1 FAIL 대응표)"
  exit 1
fi
[ "$status" = Success ] || { echo "::error::${STAGE} 실패 (${status}) — 위 ❌ FAIL 줄을 보고 dr-runbook §5-1 FAIL 대응표를 따른다"; exit 1; }
