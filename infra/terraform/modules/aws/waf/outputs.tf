# ARN 은 계정 ID 가 들어 있어 출력하지 않는다 (공개 레포·CI 로그)

output "web_acl_name" {
  description = "Web ACL 이름 (콘솔·CLI 에서 찾을 때)"
  value       = aws_wafv2_web_acl.this.name
}

output "log_group_name" {
  description = "WAF 로그가 쌓이는 CloudWatch Logs 로그 그룹"
  value       = aws_cloudwatch_log_group.this.name
}

output "associated" {
  description = "Gateway ALB 에 연결됐는지 (ALB 가 없으면 false)"
  value       = length(aws_wafv2_web_acl_association.this) > 0
}
