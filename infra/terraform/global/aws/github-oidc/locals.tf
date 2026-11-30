locals {
  tags = {
    project     = "point-platform"
    env         = "shared" # dev·prod 공용
    layer       = "global-github-oidc"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }

  oidc_host = "token.actions.githubusercontent.com"

  # ECR 에 push 할 수 있는 레포 (main 브랜치만)
  ecr_push_github_repositories = toset(["point-backend", "point-frontend"])

  # immutable subject 형식: repo:<조직>@<조직 ID>/<레포>@<레포 ID>:ref:refs/heads/main
  # 2026-07-15 이후 만든 레포의 기본값. 이름만 쓰는 옛 형식은 토큰의 sub 와 일치하지 않는다
  ecr_push_subjects = [
    for repo in local.ecr_push_github_repositories :
    "repo:${var.github_org}@${var.github_org_id}/${repo}@${var.github_repository_ids[repo]}:ref:refs/heads/main"
  ]

  # global/aws/ecr 의 repositories 와 같은 목록이어야 한다
  ecr_repositories = toset(["db-migration", "user-service", "point-command", "point-query", "event-service", "web"])

  ecr_repository_arns = [
    for name in local.ecr_repositories :
    "arn:${data.aws_partition.current.partition}:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${name}"
  ]
}
