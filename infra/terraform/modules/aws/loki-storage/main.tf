# Loki 로그 저장 버킷 (ADR-0026). Loki 는 로그 본문(chunk)과 인덱스를 여기에 쓴다 — 파드·클러스터를 다시 만들어도 로그가 남는다
# 데이터 계층(20-data)에서 쓴다: dev 에서 30-cluster 만 지워도 버킷은 남는다. 권한(Pod Identity)은 modules/aws/observability (30-cluster)
# 계정 ID 는 apply 시점에 읽는다 — 코드·Git 에 쓰지 않는다 (#100)
data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "loki" {
  bucket        = "${var.name}-loki-${data.aws_caller_identity.current.account_id}"
  force_destroy = var.force_destroy
  tags          = merge(var.tags, { Name = "${var.name}-loki" })
}

resource "aws_s3_bucket_server_side_encryption_configuration" "loki" {
  bucket = aws_s3_bucket.loki.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3. KMS 키를 쓰면 Loki 역할에 kms 권한이 추가로 필요하다
    }
  }
}

resource "aws_s3_bucket_public_access_block" "loki" {
  bucket                  = aws_s3_bucket.loki.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 버전 관리 (#330, CKV_AWS_21): 실수로 지우거나 덮어쓴 chunk·인덱스를 noncurrent_retention_days 동안 되살릴 수 있다
#   Loki compactor 의 삭제는 삭제 마커만 남기므로, 아래 수명 주기가 이전 버전과 빈 삭제 마커를 지운다 (안 지우면 비용이 계속 는다)
resource "aws_s3_bucket_versioning" "loki" {
  bucket = aws_s3_bucket.loki.id
  versioning_configuration {
    status = "Enabled"
  }
}

# 안전망: Loki compactor 가 지우지 못한 객체도 일정 기간 뒤 삭제
resource "aws_s3_bucket_lifecycle_configuration" "loki" {
  bucket = aws_s3_bucket.loki.id
  rule {
    id     = "expire-old-logs"
    status = "Enabled"
    filter {}
    expiration {
      days = var.retention_days
    }
    # 삭제·덮어쓰기로 이전 버전이 된 객체
    noncurrent_version_expiration {
      noncurrent_days = var.noncurrent_retention_days
    }
    # 끝나지 않은 멀티파트 업로드 조각 (#330, CKV_AWS_300) — 보이지 않게 저장 비용만 쌓인다
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
  # 이전 버전이 모두 지워지고 남은 삭제 마커. expiration 의 days 와 한 블록에 같이 쓸 수 없어 규칙을 나눈다
  rule {
    id     = "remove-expired-delete-markers"
    status = "Enabled"
    filter {}
    expiration {
      expired_object_delete_marker = true
    }
  }

  # 버전 관리가 먼저 켜져 있어야 noncurrent 규칙이 의미가 있다
  depends_on = [aws_s3_bucket_versioning.loki]
}

# HTTPS 가 아닌 접근 거부
data "aws_iam_policy_document" "tls_only" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.loki.arn, "${aws_s3_bucket.loki.arn}/*"]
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

resource "aws_s3_bucket_policy" "loki" {
  bucket     = aws_s3_bucket.loki.id
  policy     = data.aws_iam_policy_document.tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.loki]
}

# 접근 로그 (#330, CKV_AWS_18) → 계정 공용 접근 로그 버킷 (bootstrap/aws 가 만든다, 사람이 먼저 apply)
#   이름 규칙 point-platform-access-logs-<계정 ID> 는 bootstrap/aws 와 같아야 한다. 접두사 loki/<name>/ 으로 환경을 나눈다
resource "aws_s3_bucket_logging" "loki" {
  bucket        = aws_s3_bucket.loki.id
  target_bucket = "point-platform-access-logs-${data.aws_caller_identity.current.account_id}"
  target_prefix = "loki/${var.name}/"
}
