# ElastiCache(Valkey) CloudWatch 알람 (#415) → SNS 토픽(modules/aws/alerting, #355) → Slack
#   alarm_topic_arn 이 null 이면 알람을 만들지 않는다 (dev 는 끔 — RDS 알람 #140 과 같은 정책)
#   노드(primary·replica)마다 만든다. failover 로 역할이 바뀌어도 노드 이름은 그대로다
#   기준값은 첫 값이다. 부하 테스트(#375) 결과를 보고 조정한다

locals {
  alarms_enabled = var.alarm_topic_arn != null
  alarm_actions  = local.alarms_enabled ? [var.alarm_topic_arn] : []

  # 복제 그룹의 노드 이름은 <replication_group_id>-001, -002 ... 로 정해진다
  #   member_clusters 속성은 처음 만들 때 plan 에서 값을 모르므로 for_each 키로 쓰지 않는다
  alarm_nodes = local.alarms_enabled ? toset([
    for i in range(var.num_cache_clusters) : format("%s-%03d", aws_elasticache_replication_group.this.replication_group_id, i + 1)
  ]) : toset([])
}

# P2 메모리 — 가득 차면 판정·기록이 모두 막힌다. Stream 은 TTL 이 없어 volatile-lru 로 지울 키가 없으면 쓰기 오류 (observability.md §4)
resource "aws_cloudwatch_metric_alarm" "memory_high" {
  for_each            = local.alarm_nodes
  alarm_name          = "${each.key}-memory-high"
  alarm_description   = "[P2] Redis 메모리 사용률 ${var.alarm_memory_percent}% 초과 10분 — Stream 보존(XTRIM)·이벤트 규모 확인 (#415)"
  namespace           = "AWS/ElastiCache"
  metric_name         = "DatabaseMemoryUsagePercentage"
  dimensions          = { CacheClusterId = each.key }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_memory_percent
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}

# P2 eviction — 정상 운영에선 0. 생기면 메모리 한도에 닿아 판정용 TTL 키가 먼저 지워지는 중일 수 있다 (ADR-0007)
#   지표가 없으면(유휴) 정상으로 본다
resource "aws_cloudwatch_metric_alarm" "evictions" {
  for_each            = local.alarm_nodes
  alarm_name          = "${each.key}-evictions"
  alarm_description   = "[P2] Redis eviction 발생 — 메모리 한도 도달, 판정 키 손실 가능 (#415)"
  namespace           = "AWS/ElastiCache"
  metric_name         = "Evictions"
  dimensions          = { CacheClusterId = each.key }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}

# P2 CPU — Valkey 는 명령 처리가 단일 스레드라 vCPU 2개 이하 노드는 AWS 권장값 90 / vCPU 수 (t4g.small → 45%). 15분 연속 (5분 × 3)
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  for_each            = local.alarm_nodes
  alarm_name          = "${each.key}-cpu-high"
  alarm_description   = "[P2] Redis CPU ${var.alarm_cpu_percent}% 초과 15분 — 이벤트 부하·느린 명령 확인 (#415)"
  namespace           = "AWS/ElastiCache"
  metric_name         = "CPUUtilization"
  dimensions          = { CacheClusterId = each.key }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = var.alarm_cpu_percent
  treat_missing_data  = "missing"
  alarm_actions       = local.alarm_actions
  ok_actions          = local.alarm_actions
  tags                = var.tags
}
