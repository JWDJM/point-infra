output "web_acls" {
  description = "환경 => Web ACL 이름, 로그 그룹, ALB 연결 여부 (ARN 은 계정 ID 가 들어 있어 출력하지 않는다)"
  value = {
    for env, m in module.waf : env => {
      web_acl_name   = m.web_acl_name
      log_group_name = m.log_group_name
      associated     = m.associated
    }
  }
}

output "alarm_names" {
  description = "환경 => 입구(ALB·WAF) CloudWatch 알람 이름 (#404). 알람을 끈 환경은 빠진다"
  value = {
    for env in keys(local.alarm_envs) : env => [
      aws_cloudwatch_metric_alarm.alb_5xx_burst[env].alarm_name,
      aws_cloudwatch_metric_alarm.alb_4xx_surge[env].alarm_name,
      aws_cloudwatch_metric_alarm.waf_scanner_path[env].alarm_name,
      aws_cloudwatch_metric_alarm.alb_traffic_surge[env].alarm_name,
    ]
  }
}

output "waf_logs_delivery_streams" {
  description = "환경 => WAF 로그 S3 사본 Firehose 전달 스트림 이름 (#462). 켜지 않은 환경은 빠진다"
  value       = { for env, m in module.waf_logs : env => "point-${env}-waf-logs" }
}
