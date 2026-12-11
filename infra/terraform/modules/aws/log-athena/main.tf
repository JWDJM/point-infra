# AWS 로그 아카이브 조회 — Athena (goal #457, #465)
# 로그 아카이브(Flow Logs·DNS·CloudTrail·cwlogs)와 ALB 접근 로그 버킷을 SQL 로 조회한다.
# 사용: Athena 콘솔 → 워크그룹 <name>-logs → 데이터베이스 <name>_logs. 쿼리 예시는 docs/05-operations/observability.md
# 파티션은 전부 partition projection — 크롤러·MSCK REPAIR 불필요. 날짜는 모두 UTC (각 서비스가 UTC 날짜 폴더에 쓴다)
# 테이블 정의는 AWS Athena 문서의 DDL 을 따른다 (ALB 정규식은 문서 원문 — 바꾸지 않는다)

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  archive    = "s3://${var.log_archive_bucket}"
  alb        = "s3://${var.alb_logs_bucket}"

  # 날짜 하나(dt, yyyy/MM/dd)로 나뉜 경로의 projection
  dt_projection = {
    "projection.dt.type"          = "date"
    "projection.dt.format"        = "yyyy/MM/dd"
    "projection.dt.range"         = "${var.projection_start_date},NOW"
    "projection.dt.interval"      = "1"
    "projection.dt.interval.unit" = "DAYS"
  }
  dt_partition = [{ name = "dt", type = "string", comment = "UTC 날짜 yyyy/MM/dd" }]

  text_io = {
    input  = "org.apache.hadoop.mapred.TextInputFormat"
    output = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"
  }

  all_tables = {
    # --- VPC Flow Logs (Parquet, hive 경로 year=/month=/day=/hour=) — 열은 modules/aws/vpc/flow_logs.tf 의 log_format 필드만
    vpc_flow_logs = {
      description = "VPC Flow Logs (#459)"
      location    = "${local.archive}/AWSLogs/aws-account-id=${local.account_id}/aws-service=vpcflowlogs/aws-region=${local.region}/"
      template    = "${local.archive}/AWSLogs/aws-account-id=${local.account_id}/aws-service=vpcflowlogs/aws-region=${local.region}/year=$${year}/month=$${month}/day=$${day}/hour=$${hour}/"
      projection = {
        "projection.year.type"    = "integer"
        "projection.year.range"   = "${substr(var.projection_start_date, 0, 4)},2099"
        "projection.month.type"   = "integer"
        "projection.month.range"  = "1,12"
        "projection.month.digits" = "2"
        "projection.day.type"     = "integer"
        "projection.day.range"    = "1,31"
        "projection.day.digits"   = "2"
        "projection.hour.type"    = "integer"
        "projection.hour.range"   = "0,23"
        "projection.hour.digits"  = "2"
      }
      partitions = [
        { name = "year", type = "string", comment = "UTC 연도" },
        { name = "month", type = "string", comment = "UTC 월 (01~12)" },
        { name = "day", type = "string", comment = "UTC 일 (01~31)" },
        { name = "hour", type = "string", comment = "UTC 시 (00~23)" },
      ]
      serde        = "org.apache.hadoop.hive.ql.io.parquet.serde.ParquetHiveSerDe"
      serde_params = {}
      input        = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetInputFormat"
      output       = "org.apache.hadoop.hive.ql.io.parquet.MapredParquetOutputFormat"
      columns = [
        ["version", "int"], ["account_id", "string"], ["interface_id", "string"], ["srcaddr", "string"], ["dstaddr", "string"],
        ["srcport", "int"], ["dstport", "int"], ["protocol", "bigint"], ["packets", "bigint"], ["bytes", "bigint"],
        ["start", "bigint"], ["end", "bigint"], ["action", "string"], ["log_status", "string"],
        ["pkt_srcaddr", "string"], ["pkt_dstaddr", "string"], ["flow_direction", "string"],
      ]
    }

    # --- Route 53 Resolver DNS 쿼리 로그 (JSON, gzip)
    dns_query_logs = {
      description  = "Route 53 Resolver DNS 쿼리 로그 (#459)"
      location     = "${local.archive}/AWSLogs/${local.account_id}/vpcdnsquerylogs/${var.vpc_id}/"
      template     = "${local.archive}/AWSLogs/${local.account_id}/vpcdnsquerylogs/${var.vpc_id}/$${dt}/"
      projection   = local.dt_projection
      partitions   = local.dt_partition
      serde        = "org.openx.data.jsonserde.JsonSerDe"
      serde_params = { "ignore.malformed.json" = "true" }
      input        = local.text_io.input
      output       = local.text_io.output
      columns = [
        ["version", "string"], ["account_id", "string"], ["region", "string"], ["vpc_id", "string"],
        ["query_timestamp", "string"], ["query_name", "string"], ["query_type", "string"], ["query_class", "string"],
        ["rcode", "string"], ["answers", "array<struct<Rdata:string,Type:string,Class:string>>"],
        ["srcaddr", "string"], ["srcport", "int"], ["transport", "string"],
        ["srcids", "struct<instance:string,resolver_endpoint:string>"],
        ["firewall_rule_action", "string"], ["firewall_rule_group_id", "string"], ["firewall_domain_list_id", "string"],
      ]
    }

    # --- ALB 접근 로그 (공백 구분 텍스트 → 정규식). 정규식은 AWS 문서 원문
    alb_access_logs = {
      description  = "ALB 접근 로그 (#461)"
      location     = "${local.alb}/AWSLogs/${local.account_id}/elasticloadbalancing/${local.region}/"
      template     = "${local.alb}/AWSLogs/${local.account_id}/elasticloadbalancing/${local.region}/$${dt}/"
      projection   = local.dt_projection
      partitions   = local.dt_partition
      serde        = "org.apache.hadoop.hive.serde2.RegexSerDe"
      serde_params = { "serialization.format" = "1", "input.regex" = local.alb_regex }
      input        = local.text_io.input
      output       = local.text_io.output
      columns = [
        ["type", "string"], ["time", "string"], ["elb", "string"], ["client_ip", "string"], ["client_port", "int"],
        ["target_ip", "string"], ["target_port", "int"], ["request_processing_time", "double"],
        ["target_processing_time", "double"], ["response_processing_time", "double"], ["elb_status_code", "int"],
        ["target_status_code", "string"], ["received_bytes", "bigint"], ["sent_bytes", "bigint"],
        ["request_verb", "string"], ["request_url", "string"], ["request_proto", "string"], ["user_agent", "string"],
        ["ssl_cipher", "string"], ["ssl_protocol", "string"], ["target_group_arn", "string"], ["trace_id", "string"],
        ["domain_name", "string"], ["chosen_cert_arn", "string"], ["matched_rule_priority", "string"],
        ["request_creation_time", "string"], ["actions_executed", "string"], ["redirect_url", "string"],
        ["lambda_error_reason", "string"], ["target_port_list", "string"], ["target_status_code_list", "string"],
        ["classification", "string"], ["classification_reason", "string"], ["conn_trace_id", "string"],
        ["transformed_host", "string"], ["transformed_uri", "string"], ["request_transform_status", "string"],
        ["ip_address", "string"],
      ]
    }

    # --- CloudWatch Logs 사본 (RDS·WAF·EKS, modules/aws/log-firehose) — JSON Lines, 줄 = 구독 필터 레코드
    #   logevents 를 UNNEST 해서 본다. messagetype = 'DATA_MESSAGE' 만 (CONTROL_MESSAGE 는 연결 확인용)
    cwlogs = {
      description = "CloudWatch Logs 사본 — RDS·WAF·EKS (#462, #463, #464)"
      location    = "${local.archive}/cwlogs/"
      template    = "${local.archive}/cwlogs/$${source}/$${dt}/"
      projection = merge(local.dt_projection, {
        "projection.source.type"   = "enum"
        "projection.source.values" = join(",", var.cwlogs_sources)
      })
      partitions = concat(
        [{ name = "source", type = "string", comment = "로그 종류 = cwlogs/<source>/ (${join("·", var.cwlogs_sources)})" }],
        local.dt_partition,
      )
      serde        = "org.openx.data.jsonserde.JsonSerDe"
      serde_params = { "ignore.malformed.json" = "true" }
      input        = local.text_io.input
      output       = local.text_io.output
      columns = [
        ["messagetype", "string"], ["owner", "string"], ["loggroup", "string"], ["logstream", "string"],
        ["subscriptionfilters", "array<string>"],
        ["logevents", "array<struct<id:string,timestamp:bigint,message:string>>"],
      ]
    }

    # --- CloudTrail (계정 감사 trail, #460). 리전 폴더별 — 전역 서비스(IAM 등) 이벤트는 us-east-1
    cloudtrail = {
      description = "CloudTrail 쓰기 관리 이벤트 (#460)"
      location    = "${local.archive}/AWSLogs/${local.account_id}/CloudTrail/"
      template    = "${local.archive}/AWSLogs/${local.account_id}/CloudTrail/$${region}/$${dt}/"
      projection = merge(local.dt_projection, {
        "projection.region.type"   = "enum"
        "projection.region.values" = join(",", var.cloudtrail_regions)
      })
      partitions = concat(
        [{ name = "region", type = "string", comment = "리전 폴더 (${join("·", var.cloudtrail_regions)})" }],
        local.dt_partition,
      )
      serde        = "org.apache.hive.hcatalog.data.JsonSerDe"
      serde_params = {}
      input        = "com.amazon.emr.cloudtrail.CloudTrailInputFormat"
      output       = local.text_io.output
      columns = [
        ["eventversion", "string"],
        ["useridentity", "struct<type:string,principalid:string,arn:string,accountid:string,invokedby:string,accesskeyid:string,username:string,onbehalfof:struct<userid:string,identitystorearn:string>,sessioncontext:struct<attributes:struct<mfaauthenticated:string,creationdate:string>,sessionissuer:struct<type:string,principalid:string,arn:string,accountid:string,username:string>,ec2roledelivery:string,webidfederationdata:struct<federatedprovider:string,attributes:map<string,string>>>>"],
        ["eventtime", "string"], ["eventsource", "string"], ["eventname", "string"], ["awsregion", "string"],
        ["sourceipaddress", "string"], ["useragent", "string"], ["errorcode", "string"], ["errormessage", "string"],
        ["requestparameters", "string"], ["responseelements", "string"], ["additionaleventdata", "string"],
        ["requestid", "string"], ["eventid", "string"], ["readonly", "string"],
        ["resources", "array<struct<arn:string,accountid:string,type:string>>"],
        ["eventtype", "string"], ["apiversion", "string"], ["recipientaccountid", "string"],
        ["serviceeventdetails", "string"], ["sharedeventid", "string"], ["vpcendpointid", "string"],
        ["vpcendpointaccountid", "string"], ["eventcategory", "string"],
        ["addendum", "struct<reason:string,updatedfields:string,originalrequestid:string,originaleventid:string>"],
        ["sessioncredentialfromconsole", "string"], ["edgedevicedetails", "string"],
        ["tlsdetails", "struct<tlsversion:string,ciphersuite:string,clientprovidedhostheader:string>"],
      ]
    }
  }
  # cloudtrail 은 계정 감사 trail 이 쓰는 환경만
  tables = { for k, v in local.all_tables : k => v if k != "cloudtrail" || var.cloudtrail_enabled }

  # ALB 접근 로그 정규식 — AWS 문서 "Create the table for ALB access logs using partition projection" 원문
  #   (DDL 문자열의 \" → ", \\s → \s 로 푼 값. 마지막 ( .*)? 는 앞으로 추가될 필드를 받는 자리 — 지우지 않는다)
  alb_regex = chomp(<<-EOT
    ([^ ]*) ([^ ]*) ([^ ]*) ([^ ]*):([0-9]*) ([^ ]*)[:-]([0-9]*) ([-.0-9]*) ([-.0-9]*) ([-.0-9]*) (|[-0-9]*) (-|[-0-9]*) ([-0-9]*) ([-0-9]*) "([^ ]*) (.*) (- |[^ ]*)" "([^"]*)" ([A-Z0-9-_]+) ([A-Za-z0-9.-]*) ([^ ]*) "([^"]*)" "([^"]*)" "([^"]*)" ([-.0-9]*) ([^ ]*) "([^"]*)" "([^"]*)" "([^ ]*)" "([^\s]+?)" "([^\s]+)" "([^ ]*)" "([^ ]*)" ?([^ ]*)?(?: "([^"]*)" "([^"]*)" "([^"]*)")?(?: ([^ ]*))? ?( .*)?
  EOT
  )
}

# --- 쿼리 결과 버킷 (envs/aws-prod/20-data/dr-athena.tf 와 같은 구성) -------------------------------
# 로그 아카이브와 나눈다 — 아카이브는 Object Lock 이라 결과 파일까지 지울 수 없게 된다
resource "aws_s3_bucket" "results" {
  #checkov:skip=CKV_AWS_18:접근 로그 불필요 — 쿼리 결과 임시 보관, 기간 뒤 삭제 (#465)
  #checkov:skip=CKV_AWS_21:버전 관리 불필요 — 쿼리마다 새 파일, 기간 뒤 삭제하는 임시 결과 (#465)
  bucket        = "${var.name}-logs-athena-${local.account_id}"
  force_destroy = true # 다시 만들 수 있는 쿼리 결과만 있다
  tags          = merge(var.tags, { Name = "${var.name}-logs-athena" })
}

resource "aws_s3_bucket_server_side_encryption_configuration" "results" {
  bucket = aws_s3_bucket.results.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3 (.checkov.yaml CKV_AWS_145)
    }
  }
}

resource "aws_s3_bucket_public_access_block" "results" {
  bucket                  = aws_s3_bucket.results.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "results" {
  bucket = aws_s3_bucket.results.id
  rule {
    id     = "expire-query-results"
    status = "Enabled"
    filter {}
    expiration {
      days = var.results_expiration_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "results_tls_only" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.results.arn, "${aws_s3_bucket.results.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "results" {
  bucket     = aws_s3_bucket.results.id
  policy     = data.aws_iam_policy_document.results_tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.results]
}

# --- 워크그룹 — 결과 위치·암호화·스캔 한도를 강제한다 ----------------------------------------------
resource "aws_athena_workgroup" "this" {
  name        = "${var.name}-logs"
  description = "AWS 로그 아카이브 조회 (#465)"

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    # 파티션 조건(dt 등)을 빼먹은 전체 스캔을 막는다 (서울 약 $5/TB)
    bytes_scanned_cutoff_per_query = var.bytes_scanned_cutoff_gb * 1024 * 1024 * 1024

    result_configuration {
      output_location = "s3://${aws_s3_bucket.results.bucket}/results/"
      encryption_configuration {
        encryption_option = "SSE_S3"
      }
    }
  }

  tags = var.tags
}

# --- Glue 카탈로그 -------------------------------------------------------------------------------
resource "aws_glue_catalog_database" "this" {
  name        = replace("${var.name}_logs", "-", "_") # Athena 이름에 '-' 를 쓰지 않는다
  description = "AWS 로그 아카이브 (#457, #465)"
}

resource "aws_glue_catalog_table" "this" {
  for_each      = local.tables
  name          = each.key
  database_name = aws_glue_catalog_database.this.name
  description   = each.value.description
  table_type    = "EXTERNAL_TABLE"

  parameters = merge({
    "EXTERNAL"                  = "TRUE"
    "projection.enabled"        = "true"
    "storage.location.template" = each.value.template
  }, each.value.projection)

  dynamic "partition_keys" {
    for_each = each.value.partitions
    content {
      name    = partition_keys.value.name
      type    = partition_keys.value.type
      comment = partition_keys.value.comment
    }
  }

  storage_descriptor {
    location      = each.value.location
    input_format  = each.value.input
    output_format = each.value.output

    ser_de_info {
      serialization_library = each.value.serde
      parameters            = each.value.serde_params
    }

    dynamic "columns" {
      for_each = each.value.columns
      content {
        name = columns.value[0]
        type = columns.value[1]
      }
    }
  }
}
