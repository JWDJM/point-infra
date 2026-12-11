output "cluster_name" {
  description = "EKS 클러스터 이름"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS API 주소"
  value       = module.eks.cluster_endpoint
}

output "cluster_certificate_authority_data" {
  description = "EKS CA (base64, 공개 인증서)"
  value       = module.eks.cluster_certificate_authority_data
}

output "node_security_group_id" {
  description = "노드 SG (RDS·Redis 인바운드 규칙의 출처)"
  value       = module.eks.node_security_group_id
}

output "alb_security_group_id" {
  description = "sg-alb (point-<env>-alb)"
  value       = aws_security_group.alb.id
}

output "aws_lbc_role_arn" {
  description = "LB Controller IAM 역할"
  value       = aws_iam_role.aws_lbc.arn
}

output "eso_role_arn" {
  description = "External Secrets IAM 역할"
  value       = aws_iam_role.eso.arn
}

output "cluster_security_group_id" {
  description = "클러스터 SG (private 엔드포인트 ENI 에 붙는다) — 공용 작업 서버 443 허용 대상 (#232)"
  value       = module.eks.cluster_security_group_id
}

output "cloudwatch_log_group_name" {
  description = "컨트롤 플레인 로그(api·audit·authenticator) CloudWatch 로그 그룹 — S3 사본은 modules/aws/log-firehose (#464)"
  value       = module.eks.cloudwatch_log_group_name
}
