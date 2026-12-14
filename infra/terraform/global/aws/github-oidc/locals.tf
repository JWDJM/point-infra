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

  # Terraform 을 실행하는 레포 (point-infra) 의 immutable subject 접두어
  terraform_subject_prefix = "repo:${var.github_org}@${var.github_org_id}/point-infra@${var.github_repository_ids["point-infra"]}"

  # plan: PR(같은 레포 브랜치) + main(머지 후 apply 전 plan, workflow_dispatch)
  #   + dr-production environment: dr-failback.yml verify 단계의 aws-prod/20-data 무변경 plan (읽기 전용 역할)
  #   fork PR 은 id-token 을 받지 못하므로 여기에 해당하지 않는다
  terraform_plan_subjects = [
    "${local.terraform_subject_prefix}:pull_request",
    "${local.terraform_subject_prefix}:ref:refs/heads/main",
    "${local.terraform_subject_prefix}:environment:dr-production",
  ]

  # apply: GitHub environment 를 지정한 job 만. environment 를 쓰면 sub 에 브랜치가 빠지므로
  #   environment 설정에서 배포 브랜치를 main 으로 제한해야 한다 (terraform-apply.yml 주석 참고)
  terraform_apply_environment = "terraform-apply"
  terraform_apply_subjects    = ["${local.terraform_subject_prefix}:environment:${local.terraform_apply_environment}"]

  state_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket}"

  # global/aws/ecr 의 repositories 와 같은 목록이어야 한다
  ecr_repositories = toset(["db-migration", "user-service", "point-command", "point-query", "event-service", "web"])

  # envs/aws-prod/20-data/dr-archive.tf 의 버킷 이름 규칙과 같아야 한다 (#448)
  dr_archive_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::point-prod-dr-archive-${data.aws_caller_identity.current.account_id}"

  # dr-failback 이 SSM 명령을 보낼 수 있는 유일한 서버 — envs/aws-prod/10-network 의 ops_workstation (Name 태그) (ADR-0031)
  dr_failback_ops_server_name = "point-prod-ops-terraform"

  ecr_repository_arns = [
    for name in local.ecr_repositories :
    "arn:${data.aws_partition.current.partition}:ecr:${var.region}:${data.aws_caller_identity.current.account_id}:repository/${name}"
  ]
}
