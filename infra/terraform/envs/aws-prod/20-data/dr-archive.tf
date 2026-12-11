# DR 기간 로그·지표 장기 보관 — S3 아카이브 (#448 PR ②)
# GCP 의 GCS 아카이브(envs/gcp-dr-standby/dr-obs-archive.tf, 60일)를 Failback 뒤 이관 워크플로(#448 PR ③)가 여기로 옮긴다.
# 조회는 Athena 로 한다 (#448 후속). 이 파일은 버킷만 만든다 — 쓰기 권한은 이관 워크플로 역할이 PR ③ 에서 받는다.
# prod 에만 둔다: DR 은 prod 장애 때만 일어난다 (ADR-0003)
# 계정 ID 는 apply 시점에 읽는다 — 코드·Git 에 쓰지 않는다 (#100)
data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "dr_archive" {
  #checkov:skip=CKV_AWS_18:접근 로그 버킷이 없다 — 쓰기는 이관 워크플로만, 위변조는 Object Lock 으로 막는다 (#448)
  bucket = "${local.name}-dr-archive-${data.aws_caller_identity.current.account_id}"

  # 위변조 방지 (WORM). 버킷을 만들 때만 켤 수 있다 — 나중에 켜려면 버킷을 새로 만들어야 한다
  object_lock_enabled = true
  force_destroy       = false # 감사 기록 — 객체가 남아 있으면 destroy 가 실패한다

  tags = { Name = "${local.name}-dr-archive" }
}

# Object Lock 은 버전 관리가 켜져 있어야 한다 (켜면 AWS 가 자동으로 켜지만 코드에 드러나게 명시)
resource "aws_s3_bucket_versioning" "dr_archive" {
  bucket = aws_s3_bucket.dr_archive.id
  versioning_configuration {
    status = "Enabled"
  }
}

# 새로 들어오는 모든 객체에 365일 보존을 건다
#   GOVERNANCE: 일반 사용자·CI 는 보존 기간 동안 지우거나 덮어쓸 수 없다.
#     s3:BypassGovernanceRetention 권한이 있는 관리자만 예외로 지울 수 있다 (잘못 넣은 데이터, 프로젝트 종료 정리)
#   COMPLIANCE 는 쓰지 않는다 — root 도 기간 동안 못 지워 공용 계정에서 1년간 버킷을 정리할 수 없다
resource "aws_s3_bucket_object_lock_configuration" "dr_archive" {
  bucket = aws_s3_bucket.dr_archive.id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = 365
    }
  }
  depends_on = [aws_s3_bucket_versioning.dr_archive]
}

resource "aws_s3_bucket_server_side_encryption_configuration" "dr_archive" {
  bucket = aws_s3_bucket.dr_archive.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3 — 팀 규칙 (.checkov.yaml CKV_AWS_145). KMS 를 쓰면 이관·Athena 역할에 kms 권한이 추가로 필요하다
    }
  }
}

resource "aws_s3_bucket_public_access_block" "dr_archive" {
  bucket                  = aws_s3_bucket.dr_archive.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 수명 주기 — 보존 기간(365일)과 맞춘다
#   30일 뒤 Glacier Instant Retrieval: Athena 로 바로 조회할 수 있는 가장 싼 등급.
#     Glacier Flexible·Deep Archive 는 복원(restore) 전에는 Athena 가 읽지 못한다
#   365일 뒤 삭제: 버전 관리 버킷이라 먼저 삭제 마커가 생기고, 이전 버전이 된 객체를 1일 뒤 지운다.
#     보존 기간 안에는 lifecycle 도 지우지 못하므로 365일과 맞춘다
resource "aws_s3_bucket_lifecycle_configuration" "dr_archive" {
  bucket = aws_s3_bucket.dr_archive.id

  rule {
    id     = "archive-then-expire"
    status = "Enabled"
    filter {}

    transition {
      days          = 30
      storage_class = "GLACIER_IR"
    }
    expiration {
      days = 365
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

  depends_on = [aws_s3_bucket_versioning.dr_archive]
}

# HTTPS 가 아닌 접근 거부
data "aws_iam_policy_document" "dr_archive_tls_only" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.dr_archive.arn, "${aws_s3_bucket.dr_archive.arn}/*"]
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

resource "aws_s3_bucket_policy" "dr_archive" {
  bucket     = aws_s3_bucket.dr_archive.id
  policy     = data.aws_iam_policy_document.dr_archive_tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.dr_archive]
}
