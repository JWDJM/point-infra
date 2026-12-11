# VPC Flow Logs·Resolver 쿼리 로그 → 로그 아카이브 S3 (goal #457, #459)
# CloudWatch 전달(flow_logs.tf, dns_firewall.tf)은 그대로 두고 S3 에 사본을 하나 더 남긴다 — CloudWatch 는 단기·Grafana, S3 는 장기·Athena
# 버킷은 20-data 가 만든다 (10-network 가 먼저 apply 되므로 state 대신 이름 규칙으로 가리킨다 — modules/aws/log-archive 와 같아야 한다)
# 버킷 정책의 delivery.logs.amazonaws.com 허용(allow_aws_log_delivery, #469)이 먼저 적용돼 있어야 한다
locals {
  log_archive_bucket_arn = "arn:aws:s3:::${var.name}-log-archive-${local.account_id}"
}

# Parquet + 시간별 Hive 파티션 — Athena 가 적게 스캔한다 (경로: AWSLogs/aws-account-id=…/aws-service=vpcflowlogs/aws-region=…/year=…/month=…/day=…/hour=…/)
resource "aws_flow_log" "s3" {
  count = var.log_archive_to_s3 ? 1 : 0

  vpc_id                   = module.vpc.vpc_id
  traffic_type             = "ALL"
  log_destination_type     = "s3"
  log_destination          = local.log_archive_bucket_arn
  max_aggregation_interval = 600
  log_format               = aws_flow_log.this.log_format # CloudWatch 와 같은 필드

  destination_options {
    file_format                = "parquet"
    hive_compatible_partitions = true
    per_hour_partition         = true
  }

  tags = merge(var.tags, { Name = "${var.name}-flow-logs-s3" })
}

# 쿼리 로그는 DNS Firewall 이 켜져 있을 때만 있다 (dns_firewall.tf 와 같은 조건)
resource "aws_route53_resolver_query_log_config" "s3" {
  count           = var.log_archive_to_s3 && local.dns_firewall_enabled ? 1 : 0
  name            = "${var.name}-dns-query-s3"
  destination_arn = local.log_archive_bucket_arn
  tags            = var.tags
}

resource "aws_route53_resolver_query_log_config_association" "s3" {
  count                        = var.log_archive_to_s3 && local.dns_firewall_enabled ? 1 : 0
  resolver_query_log_config_id = aws_route53_resolver_query_log_config.s3[0].id
  resource_id                  = module.vpc.vpc_id
}
