output "ecr_push_role_arn" {
  description = "gha-ecr-push 역할 ARN. 앱 레포의 GitHub Variable AWS_ECR_ROLE_ARN 에 넣는다"
  value       = aws_iam_role.ecr_push.arn
}
