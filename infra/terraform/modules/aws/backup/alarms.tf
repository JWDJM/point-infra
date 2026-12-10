# AWS Backup 작업 실패 알림 (#419) — EventBridge 규칙 → SNS 토픽(modules/aws/alerting, #355) → Slack
#   alert_topic_arn 이 null 이면 만들지 않는다
#   vault 알림(aws_backup_vault_notifications)을 쓰지 않는 이유: Amazon Q 지원 목록에 Backup vault 알림이 없어
#     Slack 에 표시되지 않을 수 있다. EventBridge 의 AWS 서비스 이벤트는 Amazon Q 가 처리한다
#   토픽 정책·KMS 키가 events.amazonaws.com publish 를 이미 허용한다 → 새 IAM 없음
#   AWS Backup 은 EventBridge 로 best-effort(약 5분 간격) 전달한다

locals {
  alerts_enabled = var.alert_topic_arn != null
}

resource "aws_cloudwatch_event_rule" "backup_job_failed" {
  count       = local.alerts_enabled ? 1 : 0
  name        = "${var.name}-backup-job-failed"
  description = "[P2] AWS Backup 작업 실패·중단·만료 — ${aws_backup_vault.this.name} (#419)"

  # 이 vault 의 작업만 (공용 계정의 다른 백업 제외)
  event_pattern = jsonencode({
    source      = ["aws.backup"]
    detail-type = ["Backup Job State Change"]
    detail = {
      state          = ["FAILED", "ABORTED", "EXPIRED"]
      backupVaultArn = [aws_backup_vault.this.arn]
    }
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "backup_job_failed" {
  count     = local.alerts_enabled ? 1 : 0
  rule      = aws_cloudwatch_event_rule.backup_job_failed[0].name
  target_id = "alerts-sns"
  arn       = var.alert_topic_arn
}
