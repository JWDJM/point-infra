#!/usr/bin/env bash
# 앱 레포 CI 가 point-infra 에 이미지 태그 bump PR 을 만든다 (#84, #126).
# point-infra 체크아웃 루트에서 실행한다. GitHub App(point-infra-bot) 토큰이 GH_TOKEN 에 있어야 한다.
#
# usage: scripts/ci/open-bump-pr.sh <app> <tag> <overlay>=<이미지,...> [<overlay>=<이미지,...> ...]
#   app : backend | frontend  (브랜치·제목·대체 대상 구분)
#   tag : dev-sha-<커밋> | prod-sha-<커밋>  (접두사가 환경 — 같은 앱·같은 환경의 이전 bump PR 만 대체한다)
#   예  : scripts/ci/open-bump-pr.sh backend prod-sha-394a25e aws-prod=db-migration,user-service gcp-dr=db-migration
# env : GH_TOKEN, APP_SLUG(봇 slug), INFRA_REPO(<조직>/point-infra), SOURCE_COMMIT(원본 커밋 URL, 선택)
set -euo pipefail

app=${1:?app}; tag=${2:?tag}; shift 2
[ $# -gt 0 ] || { echo "::error::overlay=<이미지,...> 가 하나도 없습니다"; exit 1; }
case "$tag" in
  dev-sha-*|prod-sha-*) ;;
  *) echo "::error::태그는 dev-sha-* 또는 prod-sha-* 이어야 합니다: $tag"; exit 1 ;;
esac
stage=${tag%%-*}   # dev | prod
: "${GH_TOKEN:?}" "${APP_SLUG:?}" "${INFRA_REPO:?}"

here=$(cd "$(dirname "$0")" && pwd)
targets=""; images=""
for spec in "$@"; do
  overlay=${spec%%=*}; list=${spec#*=}
  # shellcheck disable=SC2086
  python3 "$here/set-image-tag.py" "k8s/overlays/$overlay/kustomization.yaml" "$tag" ${list//,/ }
  targets="$targets $overlay"; images="$images\n  - $overlay: ${list//,/, }"
done

if git diff --quiet; then echo "변경 없음 (이미 $tag)"; exit 0; fi
git diff

branch="bot/bump-$app-$tag"
bot_id=$(gh api "/users/${APP_SLUG}%5Bbot%5D" --jq .id)
git config user.name "${APP_SLUG}[bot]"
git config user.email "${bot_id}+${APP_SLUG}[bot]@users.noreply.github.com"
git switch -c "$branch"
git commit -qam "chore(k8s): $app 이미지 태그를 $tag 로"
git push -q origin "$branch"

if [ "$stage" = prod ]; then
  lead="**prod 승격.** 머지 = prod 배포 승인 — ArgoCD 가 동기화한다 (Sync Window 안이면 창이 끝난 뒤)."
else
  lead="dev 배포. 머지하면 ArgoCD 가 dev 에 동기화한다."
fi
body=$(printf '%s\n\n- 원본 커밋: %s\n- 태그: `%s`\n- 대상:%b\n\n자동 생성 PR (point-infra scripts/ci/open-bump-pr.sh). 이미지 태그는 이 PR 로만 바꾼다.' \
  "$lead" "${SOURCE_COMMIT:-(없음)}" "$tag" "$images")
url=$(gh pr create -R "$INFRA_REPO" --base main --head "$branch" \
  --title "chore(k8s): $app 이미지 태그를 $tag 로" --body "$body")
echo "bump PR: $url"

# 같은 앱·같은 환경의 이전 bump PR 은 새 PR 로 대체 (머지가 쌓여 충돌하는 것을 막는다)
gh pr list -R "$INFRA_REPO" --state open --json number,headRefName \
  --jq ".[] | select(.headRefName | startswith(\"bot/bump-$app-$stage-\")) | select(.headRefName != \"$branch\") | .number" |
while read -r n; do
  gh pr close "$n" -R "$INFRA_REPO" --delete-branch --comment "새 bump PR 로 대체: $url"
done
