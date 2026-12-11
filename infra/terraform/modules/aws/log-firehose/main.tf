# CloudWatch Logs → 구독 필터 → Firehose → S3 (#463, goal #457)
# RDS·WAF·EKS 처럼 CloudWatch Logs 로만 나가는 로그를 S3 에 장기 보관하고 Athena 로 조회한다 (#465).
# CloudWatch 로그 그룹(Grafana 조회·짧은 보관)은 그대로 두고 사본만 S3 로 보낸다.
#
# 구독 필터가 보내는 레코드는 gzip 된 JSON 묶음이다 → Decompression 으로 풀고 줄바꿈을 붙여 JSON Lines 로 쓴다.
# 한 줄 = { messageType, owner, logGroup, logStream, subscriptionFilters, logEvents: [{ id, timestamp, message }] }
# messageType = CONTROL_MESSAGE 는 CloudWatch 의 연결 확인용 — Athena 에서 DATA_MESSAGE 만 본다.

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.region
  partition  = data.aws_partition.current.partition
}

# 전달 실패(S3 권한·Object Lock 등) 원인은 여기에만 남는다
resource "aws_cloudwatch_log_group" "errors" {
  name              = "/aws/kinesisfirehose/${var.name}"
  retention_in_days = var.error_log_retention_days
  tags              = var.tags
}

resource "aws_cloudwatch_log_stream" "errors" {
  name           = "DestinationDelivery"
  log_group_name = aws_cloudwatch_log_group.errors.name
}

# --- Firehose → S3 역할 ---
data "aws_iam_policy_document" "firehose_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "firehose" {
  name               = "${var.name}-firehose"
  assume_role_policy = data.aws_iam_policy_document.firehose_assume.json
  tags               = var.tags
}

data "aws_iam_policy_document" "firehose" {
  statement {
    sid       = "Bucket"
    actions   = ["s3:GetBucketLocation", "s3:ListBucket", "s3:ListBucketMultipartUploads"]
    resources = [var.bucket_arn]
  }
  statement {
    sid       = "Objects"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:AbortMultipartUpload"]
    resources = ["${var.bucket_arn}/${var.prefix}*"]
  }
  statement {
    sid       = "ErrorLogs"
    actions   = ["logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.errors.arn}:log-stream:${aws_cloudwatch_log_stream.errors.name}"]
  }
}

resource "aws_iam_role_policy" "firehose" {
  name   = "s3-delivery"
  role   = aws_iam_role.firehose.id
  policy = data.aws_iam_policy_document.firehose.json
}

resource "aws_kinesis_firehose_delivery_stream" "this" {
  #checkov:skip=CKV_AWS_241:AWS 관리형 키로 암호화한다 (.checkov.yaml 의 CMK 방침과 같음). 저장은 S3 SSE-S3
  name        = var.name
  destination = "extended_s3"

  server_side_encryption {
    enabled  = true
    key_type = "AWS_OWNED_CMK"
  }

  extended_s3_configuration {
    role_arn            = aws_iam_role.firehose.arn
    bucket_arn          = var.bucket_arn
    prefix              = "${var.prefix}!{timestamp:yyyy/MM/dd}/"
    error_output_prefix = "${var.prefix}errors/!{firehose:error-output-type}/!{timestamp:yyyy/MM/dd}/"
    buffering_interval  = var.buffering_interval_seconds
    buffering_size      = var.buffering_size_mb
    compression_format  = "GZIP"
    file_extension      = ".json.gz"

    processing_configuration {
      enabled = true
      processors {
        type = "Decompression"
        parameters {
          parameter_name  = "CompressionFormat"
          parameter_value = "GZIP"
        }
      }
      processors {
        type = "AppendDelimiterToRecord"
      }
    }

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = aws_cloudwatch_log_group.errors.name
      log_stream_name = aws_cloudwatch_log_stream.errors.name
    }
  }

  tags       = var.tags
  depends_on = [aws_iam_role_policy.firehose]
}

# --- CloudWatch Logs → Firehose 역할 ---
data "aws_iam_policy_document" "logs_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["logs.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "aws:SourceArn"
      values   = ["arn:${local.partition}:logs:${local.region}:${local.account_id}:*"]
    }
  }
}

resource "aws_iam_role" "logs" {
  name               = "${var.name}-cwl"
  assume_role_policy = data.aws_iam_policy_document.logs_assume.json
  tags               = var.tags
}

data "aws_iam_policy_document" "logs" {
  statement {
    actions   = ["firehose:PutRecord", "firehose:PutRecordBatch"]
    resources = [aws_kinesis_firehose_delivery_stream.this.arn]
  }
}

resource "aws_iam_role_policy" "logs" {
  name   = "firehose-put"
  role   = aws_iam_role.logs.id
  policy = data.aws_iam_policy_document.logs.json
}

# 필터 패턴 "" = 모든 이벤트
resource "aws_cloudwatch_log_subscription_filter" "this" {
  for_each        = toset(var.log_group_names)
  name            = "${var.name}-s3"
  log_group_name  = each.value
  filter_pattern  = ""
  destination_arn = aws_kinesis_firehose_delivery_stream.this.arn
  role_arn        = aws_iam_role.logs.arn
  depends_on      = [aws_iam_role_policy.logs]
}
