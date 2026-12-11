# AWS 로그 장기 보관 버킷 (goal #457, #458) — 설명은 README.md
# 계정 ID 는 apply 시점에 읽는다 — 코드·Git 에 쓰지 않는다 (#100)
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_partition" "current" {}

locals {
  bucket_name = coalesce(var.bucket_name, "${var.name}-log-archive-${data.aws_caller_identity.current.account_id}")

  # trail 은 홈 리전(이 리전)에 만든다 — 멀티 리전 trail 도 ARN 은 홈 리전 기준
  cloudtrail_arn = var.cloudtrail_trail_name == null ? null : "arn:${data.aws_partition.current.partition}:cloudtrail:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:trail/${var.cloudtrail_trail_name}"
}

resource "aws_s3_bucket" "this" {
  #checkov:skip=CKV_AWS_18:접근 로그 불필요 — 이 버킷 자체가 로그 아카이브, 위변조는 Object Lock 으로 막는다 (#458)
  bucket = local.bucket_name

  object_lock_enabled = var.object_lock_days != null # 버킷 생성 때만 정할 수 있다 — 바꾸면 버킷을 다시 만든다
  force_destroy       = false                        # 감사 기록 — 객체가 남아 있으면 destroy 가 실패한다

  tags = merge(var.tags, { Name = coalesce(var.bucket_name, "${var.name}-log-archive") })
}

# Object Lock 은 버전 관리가 켜져 있어야 한다 (켜면 AWS 가 자동으로 켜지만 코드에 드러나게 명시)
resource "aws_s3_bucket_versioning" "this" {
  bucket = aws_s3_bucket.this.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "this" {
  count  = var.object_lock_days == null ? 0 : 1
  bucket = aws_s3_bucket.this.id
  rule {
    default_retention {
      mode = "GOVERNANCE" # s3:BypassGovernanceRetention 권한이 있는 관리자만 예외로 지울 수 있다
      days = var.object_lock_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.this]
}

# Object Lock 을 선택으로 바꾸면서 count 를 붙였다 — 기존 dev·prod 로그 아카이브의 주소만 옮긴다 (재생성 없음, #461)
moved {
  from = aws_s3_bucket_object_lock_configuration.this
  to   = aws_s3_bucket_object_lock_configuration.this[0]
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3 — 팀 규칙 (.checkov.yaml CKV_AWS_145). 로그 전달 서비스가 KMS 키 권한 없이 쓸 수 있다
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id

  rule {
    id     = "archive-then-expire"
    status = "Enabled"
    filter {}

    dynamic "transition" {
      for_each = var.glacier_ir_after_days == null ? [] : [var.glacier_ir_after_days]
      content {
        days          = transition.value
        storage_class = "GLACIER_IR"
      }
    }
    # 버전 관리 버킷이라 먼저 삭제 마커가 생기고, 이전 버전이 된 객체를 1일 뒤 지운다
    expiration {
      days = var.expiration_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  # 이전 버전까지 지워진 뒤 남는 삭제 마커 정리 (expiration days 와 같은 rule 에 둘 수 없다)
  rule {
    id     = "cleanup-delete-markers"
    status = "Enabled"
    filter {}

    expiration {
      expired_object_delete_marker = true
    }
  }

  depends_on = [aws_s3_bucket_versioning.this]
}

# HTTPS 가 아닌 접근 거부 + 서비스별 로그 전달 허용(extra_policy_documents)
data "aws_iam_policy_document" "this" {
  source_policy_documents = var.extra_policy_documents

  # AWS 로그 전달 서비스 — 우리 계정의 로그 전달만, AWSLogs/<계정 ID>/ 아래에만 쓴다 (AWS 공식 정책 형식, #459)
  dynamic "statement" {
    for_each = var.allow_aws_log_delivery ? [1] : []
    content {
      sid     = "AWSLogDeliveryWrite"
      effect  = "Allow"
      actions = ["s3:PutObject"]
      # VPC Flow Logs 의 hive 경로(hive_compatible_partitions)는 AWSLogs/aws-account-id=<계정 ID>/ 로 시작한다 (#459)
      resources = [
        "${aws_s3_bucket.this.arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*",
        "${aws_s3_bucket.this.arn}/AWSLogs/aws-account-id=${data.aws_caller_identity.current.account_id}/*",
      ]
      principals {
        type        = "Service"
        identifiers = ["delivery.logs.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "s3:x-amz-acl"
        values   = ["bucket-owner-full-control"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [data.aws_caller_identity.current.account_id]
      }
      condition {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:*"]
      }
    }
  }

  dynamic "statement" {
    for_each = var.allow_aws_log_delivery ? [1] : []
    content {
      sid       = "AWSLogDeliveryAclCheck"
      effect    = "Allow"
      actions   = ["s3:GetBucketAcl", "s3:ListBucket"]
      resources = [aws_s3_bucket.this.arn]
      principals {
        type        = "Service"
        identifiers = ["delivery.logs.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [data.aws_caller_identity.current.account_id]
      }
      condition {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:*"]
      }
    }
  }

  # CloudTrail — 지정한 trail 만 (aws:SourceArn), AWSLogs/<계정 ID>/ 아래에만 (AWS 공식 정책 형식, #460)
  dynamic "statement" {
    for_each = var.cloudtrail_trail_name == null ? [] : [1]
    content {
      sid       = "CloudTrailAclCheck"
      effect    = "Allow"
      actions   = ["s3:GetBucketAcl"]
      resources = [aws_s3_bucket.this.arn]
      principals {
        type        = "Service"
        identifiers = ["cloudtrail.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceArn"
        values   = [local.cloudtrail_arn]
      }
    }
  }

  dynamic "statement" {
    for_each = var.cloudtrail_trail_name == null ? [] : [1]
    content {
      sid       = "CloudTrailWrite"
      effect    = "Allow"
      actions   = ["s3:PutObject"]
      resources = ["${aws_s3_bucket.this.arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
      principals {
        type        = "Service"
        identifiers = ["cloudtrail.amazonaws.com"]
      }
      condition {
        test     = "StringEquals"
        variable = "s3:x-amz-acl"
        values   = ["bucket-owner-full-control"]
      }
      condition {
        test     = "StringEquals"
        variable = "aws:SourceArn"
        values   = [local.cloudtrail_arn]
      }
    }
  }

  # ALB 접근 로그 — 우리 계정·이 리전의 로드밸런서만 (AWS 공식 정책: 서비스 주체 방식, 리전별 ELB 계정 ID 방식은 legacy, #461)
  dynamic "statement" {
    for_each = var.allow_elb_log_delivery ? [1] : []
    content {
      sid       = "ELBAccessLogDelivery"
      effect    = "Allow"
      actions   = ["s3:PutObject"]
      resources = ["${aws_s3_bucket.this.arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"]
      principals {
        type        = "Service"
        identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"]
      }
      condition {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:elasticloadbalancing:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:loadbalancer/*"]
      }
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.this.arn, "${aws_s3_bucket.this.arn}/*"]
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

resource "aws_s3_bucket_policy" "this" {
  bucket     = aws_s3_bucket.this.id
  policy     = data.aws_iam_policy_document.this.json
  depends_on = [aws_s3_bucket_public_access_block.this]
}
