output "ecr_push_role_arn" {
  description = "gha-ecr-push 역할 ARN. 앱 레포의 GitHub Variable AWS_ECR_ROLE_ARN 에 넣는다"
  value       = aws_iam_role.ecr_push.arn
}

output "terraform_plan_role_arn" {
  description = "gha-terraform-plan 역할 ARN. point-infra 의 GitHub Secret AWS_TF_PLAN_ROLE_ARN 에 넣는다"
  value       = aws_iam_role.terraform_plan.arn
}

output "terraform_apply_role_arn" {
  description = "gha-terraform-apply 역할 ARN. point-infra 의 GitHub Secret AWS_TF_APPLY_ROLE_ARN 에 넣는다"
  value       = aws_iam_role.terraform_apply.arn
}

output "dr_archive_export_role_arn" {
  description = "gha-dr-archive-export 역할 ARN. point-infra 의 GitHub Secret AWS_DR_ARCHIVE_ROLE_ARN 에 넣는다 (#448)"
  value       = aws_iam_role.dr_archive_export.arn
}

output "dr_failback_role_arn" {
  description = "gha-dr-failback 역할 ARN. point-infra 의 GitHub Secret AWS_DR_FAILBACK_ROLE_ARN 에 넣는다 (ADR-0031)"
  value       = aws_iam_role.dr_failback.arn
}
