# Terraform state 저장소 (aws-main 전용)
terraform {
  required_version = ">= 1.10"
  required_providers { aws = { source = "hashicorp/aws", version = "~> 6.0" } }
}
provider "aws" { region = "ap-northeast-2" }

variable "bucket_name" { type = string } # 예: point-platform-tfstate-<account_id>

resource "aws_s3_bucket" "state" {
  bucket = var.bucket_name
  lifecycle { prevent_destroy = true }
}
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "aws:kms" }
  }
}
resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ── state 버킷 수명 주기 (#330, CKV2_AWS_61) ───────────────────────────────────
# 이전 버전은 state 복구 수단이다: 최근 20개는 기간과 상관없이 남기고, 그보다 오래된 것만 90일 뒤 지운다
#   CI apply 역할은 이 버킷의 수명 주기를 바꿀 수 없다 (github-oidc guardrails ProtectStateBucket) → 이 root 는 사람이 apply
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days           = 90
      newer_noncurrent_versions = 20
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# ── 계정 공용 S3 접근 로그 버킷 (#330, CKV_AWS_18) ──────────────────────────────
# state 버킷과 환경별 Loki 버킷(modules/aws/loki-storage)이 여기로 접근 로그를 보낸다. 출처별 접두사: tfstate/, loki/<env>/
#   이름 point-platform-access-logs-<계정 ID> — 계정 ID 는 apply 시점에 읽는다 (#100). Loki 버킷과 같은 리전이어야 한다
#   접근 로그 대상 버킷은 SSE-KMS 를 쓸 수 없다 → SSE-S3
data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "access_logs" {
  #checkov:skip=CKV_AWS_18:접근 로그 버킷 자신 — 자기에게 접근 로그를 보내면 로그가 끝없이 생긴다
  #checkov:skip=CKV_AWS_21:로그는 S3 로깅 서비스만 쓰고 수명 주기로만 지운다. 이전 버전을 둘 이유가 없다
  bucket = "point-platform-access-logs-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_public_access_block" "access_logs" {
  bucket                  = aws_s3_bucket.access_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ACL 을 쓰지 않는다 — 로그 전달 권한은 아래 버킷 정책으로 준다
resource "aws_s3_bucket_ownership_controls" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_lifecycle_configuration" "access_logs" {
  bucket = aws_s3_bucket.access_logs.id
  rule {
    id     = "expire-access-logs"
    status = "Enabled"
    filter {}
    expiration { days = 90 }
    abort_incomplete_multipart_upload { days_after_initiation = 1 }
  }
}

data "aws_iam_policy_document" "access_logs" {
  # S3 로깅 서비스가 이 계정 버킷의 로그만 쓸 수 있다
  statement {
    sid       = "S3ServerAccessLogsPolicy"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.access_logs.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["logging.s3.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
  # HTTPS 가 아닌 접근 거부 (Loki 버킷과 같은 방식)
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.access_logs.arn, "${aws_s3_bucket.access_logs.arn}/*"]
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

resource "aws_s3_bucket_policy" "access_logs" {
  bucket     = aws_s3_bucket.access_logs.id
  policy     = data.aws_iam_policy_document.access_logs.json
  depends_on = [aws_s3_bucket_public_access_block.access_logs]
}

resource "aws_s3_bucket_logging" "state" {
  bucket        = aws_s3_bucket.state.id
  target_bucket = aws_s3_bucket.access_logs.id
  target_prefix = "tfstate/"
  depends_on    = [aws_s3_bucket_policy.access_logs]
}

output "access_log_bucket" {
  description = "계정 공용 S3 접근 로그 버킷 이름"
  value       = aws_s3_bucket.access_logs.bucket
}
