#!/usr/bin/env bash
# 이 실행의 Terraform 코드가 main 최신과 같은지 확인한다 (#237)
#
# GitHub Actions 의 re-run 은 원래 실행의 커밋을 그대로 쓴다. 옛 실행을 re-run 하면 그 뒤 main 에 들어간
# 리소스를 옛 코드 기준으로 지운다 (2026-12-07 사고: 공용 작업 서버·Secrets Manager 칸 삭제).
#
# 비교 대상은 커밋 전체가 아니라 infra/terraform 만이다 — 이미지 태그 bump·문서처럼 Terraform 과 무관한 머지가
# 그 사이에 있어도, 승인을 기다리던 정상 실행은 막지 않는다.
#
# 사용: actions/checkout 뒤에 실행 (얕은 checkout 이어도 된다 — 두 커밋의 트리만 비교한다)
set -euo pipefail

git fetch --no-tags --quiet --depth=1 origin main
main_sha=$(git rev-parse FETCH_HEAD)
run_sha=$(git rev-parse HEAD)

if git diff --quiet "$run_sha" "$main_sha" -- infra/terraform; then
  echo "infra/terraform 이 main 최신과 같다 (실행 ${run_sha:0:7} · main ${main_sha:0:7})"
  exit 0
fi

echo "::error title=오래된 Terraform 코드::이 실행(${run_sha:0:7})의 infra/terraform 이 main 최신(${main_sha:0:7})과 다르다. 옛 실행을 re-run 하면 그 뒤에 추가된 리소스를 지운다 — re-run 하지 말고 최신 main 으로 다시 실행한다: gh workflow run terraform-apply.yml -f root=<root> (#237)"
echo "main 과 다른 Terraform 파일:"
git diff --stat "$run_sha" "$main_sha" -- infra/terraform
exit 1
