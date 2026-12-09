# RDS CloudWatch 알람 (#140) → SNS 토픽(modules/aws/alerting, #355) → Slack
#   alarm_topic_arn 이 null 이면 알람을 만들지 않는다 (dev 는 끔 — 알림 피로·비용)
#   기준값은 첫 값이다. 실제 지표를 보고 조정한다 (#140)

locals {
  alarms_enabled = var.alarm_topic_arn != null
  alarm_actions  = local.alarms_enabled ? [var.alarm_topic_arn] : []
  db_dimensions  = { DBInstanceIdentifier = aws_db_instance.this.identifier }
}

# P1 디스크 부족 — 차면 DB 쓰기가 멈춘다. 스토리지 자동 확장(max_allocated_storage)이 먼저 늘리지만
#   상한에 닿았거나 6시간 안에 다시 늘려야 할 만큼 빠르게 찰 때 알린다
resource "aws_cloudwatch_metric_alarm" "free_storage_low" {
  count               = local.alarms_enabled ? 1 : 0
  alarm_name          = "${var.name}-rds-free-storage-low"
  alarm_description   = "[P1] RDS 남은 디스크 ${var.alarm_free_storage_gb}GB 미만 (#140)"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = local.db_dimensions
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "LessThanThreshold"
  threshold           = var.alarm_free_storage_gb * 1024 * 1024 * 1024 # 바이트
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}

# P2 복제 slot 비대 (observability.md §4) — Cloud SQL 구독(DR 복제)이 멈춰 WAL 이 쌓이는 중. max_slot_wal_keep_size 를 넘으면 slot 이 무효화돼 구독을 다시 만들어야 한다
#   slot 이 없을 때(구독 전, dev)는 지표가 없다 → notBreaching
resource "aws_cloudwatch_metric_alarm" "replication_slot_lag" {
  count               = local.alarms_enabled ? 1 : 0
  alarm_name          = "${var.name}-rds-replication-slot-lag"
  alarm_description   = "[P2] RDS 복제 slot 이 붙잡은 WAL 이 max_slot_wal_keep_size 의 ${var.alarm_slot_lag_percent}% 초과 — GCP 복제 지연·중단 의심 (#140, ADR-0020)"
  namespace           = "AWS/RDS"
  metric_name         = "OldestReplicationSlotLag"
  dimensions          = local.db_dimensions
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.max_slot_wal_keep_size_mb * 1024 * 1024 * var.alarm_slot_lag_percent / 100 # 바이트
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}

# P2 CPU — 10분 연속 (5분 × 2)
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  count               = local.alarms_enabled ? 1 : 0
  alarm_name          = "${var.name}-rds-cpu-high"
  alarm_description   = "[P2] RDS CPU ${var.alarm_cpu_percent}% 초과 10분 (#140)"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = local.db_dimensions
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_cpu_percent
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}

# P2 접속 수 — max_connections 에 닿으면 새 접속이 거부된다 (이벤트 폭주 때 먼저 터지는 곳)
resource "aws_cloudwatch_metric_alarm" "connections_high" {
  count               = local.alarms_enabled ? 1 : 0
  alarm_name          = "${var.name}-rds-connections-high"
  alarm_description   = "[P2] RDS 접속 수 ${var.alarm_connections} 초과 (max_connections 의 약 80%) 10분 (#140)"
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  dimensions          = local.db_dimensions
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_connections
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}
