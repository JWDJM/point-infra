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
  }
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
