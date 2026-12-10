output "instance_ids" {
  description = "SSM 접속 대상 (aws ssm start-session --target <id>)"
  value       = aws_instance.this[*].id
}

output "role_arn" {
  description = "부하 발생기 역할 ARN (SSM 접속 권한만)"
  value       = aws_iam_role.this.arn
}

output "security_group_id" {
  description = "부하 발생기 SG (인바운드 없음)"
  value       = aws_security_group.this.id
}
