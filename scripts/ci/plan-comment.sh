#!/usr/bin/env bash
# terraform plan 요약을 PR 코멘트로 남긴다 — root 마다 코멘트 하나, 새 push 때 같은 코멘트를 고친다 (#203)
#
# 사용: plan-comment.sh <root> <status> [plan-file]
#   root   : infra/terraform 아래 경로 (예: envs/aws-prod/20-data)
#   status : planned | failed | validate-only
#   plan   : status=planned 일 때 `terraform plan -out` 파일 (현재 디렉터리에서 terraform show 로 읽는다)
# 환경 변수: GH_TOKEN, GITHUB_REPOSITORY, PR_NUMBER, RUN_URL
#
# Public 레포라 리소스 주소와 동작(create/update/delete)만 남긴다 — 속성 값은 쓰지 않는다.
# 주소의 for_each 키에 계정 ID·ARN 이 들어갈 수 있어 12자리 숫자와 arn: 문자열은 가린다.
set -euo pipefail

ROOT="$1"
STATUS="$2"
PLAN="${3:-}"
MARKER="<!-- terraform-plan:${ROOT} -->"
MAX_LINES=50

mask() { sed -E 's/arn:aws[a-z-]*:[^ `"]*/arn:***/g; s/[0-9]{12}/************/g'; }

body=$(mktemp)
{
  echo "$MARKER"
  case "$STATUS" in
    planned)
      json=$(terraform show -json "$PLAN")
      # no-op·read 는 빼고, 동작별로 센다 (교체 = delete+create)
      changes=$(jq -r '
        [.resource_changes[]? | select(.change.actions != ["no-op"] and .change.actions != ["read"])]
        | map({a: (if (.change.actions | index("delete")) and (.change.actions | index("create")) then "replace"
                   else .change.actions[0] end), addr: .address})' <<<"$json")
      count() { jq --arg a "$1" '[.[] | select(.a == $a)] | length' <<<"$changes"; }
      add=$(count create); chg=$(count update); del=$(count delete); rep=$(count replace)
      total=$(jq 'length' <<<"$changes")
      if [ "$total" -eq 0 ]; then
        echo "### ✅ \`${ROOT}\` — 변경 없음"
      else
        icon="📝"; [ "$del" -gt 0 ] || [ "$rep" -gt 0 ] && icon="⚠️"
        echo "### ${icon} \`${ROOT}\` — ${add} 추가 · ${chg} 변경 · ${rep} 교체 · ${del} 삭제"
        echo
        echo '```diff'
        # head 로 자르지 않는다: pipefail 에서 앞 명령이 SIGPIPE 로 실패한다
        jq -r --argjson n "$MAX_LINES" '.[:$n][] | (if .a == "create" then "+ " elif .a == "delete" then "- " elif .a == "replace" then "! " else "~ " end)
               + .a + " " + .addr' <<<"$changes" | mask
        echo '```'
        [ "$total" -gt "$MAX_LINES" ] && echo "_외 $((total - MAX_LINES))개 — 전체는 Actions 로그_"
      fi
      ;;
    failed)
      echo "### ❌ \`${ROOT}\` — plan 실패"
      echo
      echo "fmt·tflint·validate·plan 중 실패한 단계를 Actions 로그에서 확인한다."
      ;;
    validate-only)
      echo "### ☑️ \`${ROOT}\` — 원격 plan 없음 (fmt·tflint·validate 통과)"
      echo
      echo "30-cluster 는 공용 작업 서버에서 plan (#116, #232), GCP root 는 \`GCP_TF_ENABLED\` 전, AWS 는 \`TF_PLAN_ENABLED\` 전에는 원격 plan 을 하지 않는다."
      ;;
    *) echo "unknown status: $STATUS" >&2; exit 1 ;;
  esac
  echo
  echo "<sub>[실행 로그](${RUN_URL}) · 커밋 \`${GITHUB_SHA:0:7}\`</sub>"
} >"$body"

# 같은 root 의 이전 코멘트가 있으면 고친다 (봇이 단 것 중 marker 가 같은 것)
existing=$(gh api --paginate "repos/${GITHUB_REPOSITORY}/issues/${PR_NUMBER}/comments" \
  --jq ".[] | select(.user.login == \"github-actions[bot]\" and (.body | startswith(\"${MARKER}\"))) | .id" | sed -n 1p)
if [ -n "$existing" ]; then
  gh api --method PATCH "repos/${GITHUB_REPOSITORY}/issues/comments/${existing}" -F body=@"$body" --silent
else
  gh api --method POST "repos/${GITHUB_REPOSITORY}/issues/${PR_NUMBER}/comments" -F body=@"$body" --silent
fi
