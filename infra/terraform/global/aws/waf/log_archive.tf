# WAF 로그 S3 사본 (goal #457, #462). WAF 로깅 대상은 하나만 고를 수 있다 → CloudWatch Logs(Grafana 조회·알람)는 그대로 두고
# 구독 필터 → Firehose 로 로그 아카이브(envs/aws-<env>/20-data module.log_archive)에 사본을 남긴다. Athena 테이블은 #465
# 로그는 규칙에 걸린 요청만 남는다 (modules/aws/waf 의 logging_filter)
data "aws_caller_identity" "current" {}

locals {
  waf_log_archive_envs = { for env, v in local.environments : env => v if v.log_archive_to_s3 }
}

module "waf_logs" {
  source   = "../../../modules/aws/log-firehose"
  for_each = local.waf_log_archive_envs

  name = "point-${each.key}-waf-logs"
  # 버킷 이름은 20-data 의 modules/aws/log-archive 규칙(<name>-log-archive-<계정 ID>). 계정 ID 는 Git 에 적지 않는다 (#100)
  bucket_arn      = "arn:aws:s3:::point-${each.key}-log-archive-${data.aws_caller_identity.current.account_id}"
  prefix          = "cwlogs/waf/"
  log_group_names = [module.waf[each.key].log_group_name]
  tags            = { env = each.key } # 나머지 공통 태그는 provider default_tags
}
