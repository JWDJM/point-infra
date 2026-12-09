output "topic_arn" {
  description = "알림 SNS 토픽 ARN — CloudWatch 알람 alarm_actions·Budgets·Backup 알림에 넣는다"
  value       = aws_sns_topic.this.arn
}

output "slack_enabled" {
  description = "Slack 채널 연결 여부 (slack_team_id·slack_channel_id 가 모두 있을 때 true)"
  value       = local.slack_enabled
}
