output "role_arn" {
  description = "서버 역할 ARN — 30-cluster 가 EKS Access Entry 관리자에 추가한다"
  value       = aws_iam_role.this.arn
}

output "security_group_id" {
  description = "서버 SG — 30-cluster 가 EKS 클러스터 SG 443 인바운드를 연다"
  value       = aws_security_group.this.id
}

output "instance_id" {
  description = "SSM 접속 대상 (aws ssm start-session --target <id>)"
  value       = aws_instance.this.id
}
