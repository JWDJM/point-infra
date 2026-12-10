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

# CloudWatch 알람의 WAFV2 지표 차원 값 (global/aws/waf/alarms.tf, #404)
output "web_acl_metric_name" {
  description = "Web ACL 지표 이름 — AWS/WAFV2 지표의 WebACL 차원"
  value       = aws_wafv2_web_acl.this.visibility_config[0].metric_name
}

output "scanner_path_metric_name" {
  description = "스캔 경로 탐지 규칙의 지표 이름 — AWS/WAFV2 지표의 Rule 차원"
  value       = "${var.name}-scanner-path-probe"
}
