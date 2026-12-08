#!/usr/bin/env bash
# Terraform drift 감지 (#202) — 운영 중인 root 를 plan 해서 코드와 실제 인프라가 다르면 이슈로 알린다
#
# 사용: drift-detect.sh <aws-root...> [-- <gcp-root...>]
#   AWS root 는 TF_STATE_BUCKET, GCP root 는 GCP_TF_STATE_BUCKET 으로 init 한다 (자격 증명은 워크플로가 미리 설정)
# 환경 변수: GH_TOKEN, GITHUB_REPOSITORY, RUN_URL, TF_STATE_BUCKET, GCP_TF_STATE_BUCKET(GCP root 가 있을 때)
#   CLUSTER_DRIFT_ENVS (선택, 예 "dev prod"): 공용 작업 서버가 남긴 30-cluster plan 결과(SSM /point/<env>/drift/30-cluster, #274)도 함께 보고
#
# plan -detailed-exitcode: 0 = 변경 없음, 2 = 변경 있음(drift), 1 = 실패
# 열린 drift 이슈(제목 "[drift]")가 있으면 댓글, 없으면 새로 연다. drift·실패가 없으면 아무것도 남기지 않는다.
# Public 레포라 리소스 주소·동작만 쓰고 계정 ID·ARN 은 가린다 (plan-comment.sh 와 같은 규칙)
set -uo pipefail

TITLE="[drift] Terraform 코드와 실제 인프라 불일치"
MAX_LINES=50
mask() { sed -E 's/arn:aws[a-z-]*:[^ `"]*/arn:***/g; s/[0-9]{12}/************/g'; }

report=$(mktemp)
drifted=0
failed=0
cloud=aws

for r in "$@"; do
  if [ "$r" = "--" ]; then cloud=gcp; continue; fi
  dir="infra/terraform/$r"
  bucket=$TF_STATE_BUCKET; [ "$cloud" = gcp ] && bucket=$GCP_TF_STATE_BUCKET
  echo "::group::plan $r"
  if ! terraform -chdir="$dir" init -input=false -no-color -backend-config="bucket=$bucket"; then
    code=1
  else
    terraform -chdir="$dir" plan -input=false -no-color -lock=false -detailed-exitcode -out=tfplan
    code=$?
  fi
  echo "::endgroup::"
  case $code in
    0) echo "✅ $r: 변경 없음" ;;
    2)
      drifted=$((drifted + 1))
      echo "⚠️ $r: drift"
      {
        echo "#### ⚠️ \`$r\`"
        echo '```diff'
        terraform -chdir="$dir" show -json tfplan | jq -r --argjson n "$MAX_LINES" '
          [.resource_changes[]? | select(.change.actions != ["no-op"] and .change.actions != ["read"])][:$n][]
          | (.change.actions | if index("delete") and index("create") then "! replace"
                               elif .[0] == "create" then "+ create" elif .[0] == "delete" then "- delete"
                               else "~ " + .[0] end) + " " + .address' | mask
        echo '```'
      } >>"$report"
      ;;
    *)
      failed=$((failed + 1))
      echo "❌ $r: plan 실패"
      echo "#### ❌ \`$r\` — plan 실패 (drift 확인 못 함, 실행 로그 확인)" >>"$report"
      ;;
  esac
done

# 30-cluster (#274): CI 가 EKS API 에 닿지 못해 직접 plan 하지 않는다 — 작업 서버 timer(월 08:30 KST)가 남긴 결과를 읽는다
#   결과가 없거나 36시간보다 오래됐으면(서버가 꺼져 있었거나 timer 실패) 확인 못 한 것으로 보고 실패로 센다
MAX_AGE=$((36 * 3600))
for e in ${CLUSTER_DRIFT_ENVS:-}; do
  r="envs/aws-$e/30-cluster"
  v=$(aws ssm get-parameter --name "/point/$e/drift/30-cluster" --query Parameter.Value --output text 2>/dev/null || true)
  status=$(jq -r '.status // empty' <<<"$v" 2>/dev/null || true)
  at=$(jq -r '.checked_at // 0' <<<"$v" 2>/dev/null || echo 0)
  commit=$(jq -r '.commit // "?"' <<<"$v" 2>/dev/null || echo "?")
  when=$(TZ=Asia/Seoul date -d "@$at" '+%Y-%m-%d %H:%M KST' 2>/dev/null || echo "?")
  if [ -z "$status" ] || [ $(( $(date +%s) - at )) -gt "$MAX_AGE" ]; then
    failed=$((failed + 1))
    echo "❌ $r: 작업 서버 결과 없음·오래됨 ($when)"
    echo "#### ❌ \`$r\` — 작업 서버 plan 결과가 없거나 오래됨 (마지막 $when). 서버에서 \`systemctl status point-drift-30-cluster\` 확인" >>"$report"
    continue
  fi
  case $status in
    ok) echo "✅ $r: 변경 없음 (작업 서버 $when, $commit)" ;;
    drift)
      drifted=$((drifted + 1))
      echo "⚠️ $r: drift (작업 서버 $when, $commit)"
      {
        echo "#### ⚠️ \`$r\` (작업 서버 plan $when, \`$commit\`)"
        echo '```diff'
        jq -r '.changes[]' <<<"$v" | mask
        echo '```'
      } >>"$report"
      ;;
    *)
      failed=$((failed + 1))
      echo "❌ $r: 작업 서버 plan 실패 ($when)"
      echo "#### ❌ \`$r\` — 작업 서버 plan 실패 ($when). 서버에서 \`journalctl -u point-drift-30-cluster\` 확인" >>"$report"
      ;;
  esac
done

if [ "$drifted" -eq 0 ] && [ "$failed" -eq 0 ]; then
  echo "drift 없음"
  echo "### ✅ drift 없음 ($*)" >>"$GITHUB_STEP_SUMMARY"
  exit 0
fi

body=$(mktemp)
{
  echo "**$(TZ=Asia/Seoul date '+%Y-%m-%d %H:%M KST')** — drift ${drifted}개 root, 실패 ${failed}개 root · [실행 로그](${RUN_URL})"
  echo
  echo "apply 하면: \`+\` 실제에 없어 다시 만듦 · \`-\` 코드에 없어 지움 · \`~\` 실제 값을 코드 값으로 되돌림 · \`!\` 지우고 다시 만듦"
  echo
  cat "$report"
  echo
  echo "콘솔·로컬 변경(AGENTS §4.1 ④)인지 확인하고, 코드에 반영하거나 CI apply 로 되돌린다. 30-cluster 는 작업 서버에서 \`point-tf 30-cluster plan\` 으로 확인하고 사람이 apply 한다 (#274)."
} >"$body"
cat "$body" >>"$GITHUB_STEP_SUMMARY"

existing=$(gh issue list -R "$GITHUB_REPOSITORY" --state open --search "\"[drift]\" in:title" \
  --json number,title --jq ".[] | select(.title == \"$TITLE\") | .number" | sed -n 1p)
if [ -n "$existing" ]; then
  gh issue comment "$existing" -R "$GITHUB_REPOSITORY" --body-file "$body"
else
  gh issue create -R "$GITHUB_REPOSITORY" --title "$TITLE" --body-file "$body"
fi
# 실패한 root 가 있으면 워크플로도 실패로 표시한다 (drift 만 있으면 이슈로 충분)
[ "$failed" -eq 0 ]
