# DR 아카이브 조회 — Athena (#455)
# S3 아카이브(dr-archive.tf)의 gcp-logs/<로그 이름>/YYYY/MM/DD/ 에 이관된 Cloud Logging JSON 을 SQL 로 조회한다.
# 사용: Athena 콘솔 → 워크그룹 point-prod-dr-archive → 데이터베이스 point_prod_dr_archive. 쿼리 예시는 dr-runbook 5-1

# --- 쿼리 결과 버킷 --------------------------------------------------------------------------------
# 아카이브 버킷과 나눈다 — 아카이브는 Object Lock 365일이라 결과 파일까지 1년간 지울 수 없게 된다
resource "aws_s3_bucket" "athena_results" {
  #checkov:skip=CKV_AWS_18:접근 로그 버킷이 없다 — 쿼리 결과 임시 보관, 30일 뒤 삭제 (#455)
  #checkov:skip=CKV_AWS_21:버전 관리 불필요 — 쿼리마다 새 파일, 30일 뒤 삭제하는 임시 결과 (#455)
  bucket        = "${local.name}-athena-results-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # 다시 만들 수 있는 쿼리 결과만 있다

  tags = { Name = "${local.name}-athena-results" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "athena_results" {
  bucket = aws_s3_bucket.athena_results.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3 — 팀 규칙 (.checkov.yaml CKV_AWS_145)
    }
  }
}

resource "aws_s3_bucket_public_access_block" "athena_results" {
  bucket                  = aws_s3_bucket.athena_results.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# 결과에 로그 원문이 들어간다 — 오래 두지 않는다
resource "aws_s3_bucket_lifecycle_configuration" "athena_results" {
  bucket = aws_s3_bucket.athena_results.id
  rule {
    id     = "expire-query-results"
    status = "Enabled"
    filter {}

    expiration {
      days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "athena_results_tls_only" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.athena_results.arn, "${aws_s3_bucket.athena_results.arn}/*"]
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

resource "aws_s3_bucket_policy" "athena_results" {
  bucket     = aws_s3_bucket.athena_results.id
  policy     = data.aws_iam_policy_document.athena_results_tls_only.json
  depends_on = [aws_s3_bucket_public_access_block.athena_results]
}

# --- 워크그룹 -------------------------------------------------------------------------------------
# 결과 위치·암호화를 워크그룹이 강제한다 (사용자가 다른 위치로 바꿀 수 없다)
resource "aws_athena_workgroup" "dr_archive" {
  name        = "${local.name}-dr-archive"
  description = "DR 로그 아카이브 조회 (#455)"

  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    # 쿼리 한 번에 10GB 까지만 스캔 (Athena 는 스캔량 과금, 서울 약 $5/TB → 한 번에 최대 약 $0.05)
    #   파티션 조건(log·dt)을 빼먹은 전체 스캔을 막는다
    bytes_scanned_cutoff_per_query = 10737418240

    result_configuration {
      output_location = "s3://${aws_s3_bucket.athena_results.bucket}/results/"
      encryption_configuration {
        encryption_option = "SSE_S3"
      }
    }
  }
}

# --- Glue 카탈로그 --------------------------------------------------------------------------------
resource "aws_glue_catalog_database" "dr_archive" {
  name        = replace("${local.name}_dr_archive", "-", "_") # point_prod_dr_archive — Athena 이름에 '-' 를 쓰지 않는다
  description = "DR 로그 아카이브 (#448, #455)"
}

# Cloud Logging LogEntry JSON (한 줄에 한 건). 공통 필드만 열로 둔다
#   textPayload: Cloud SQL·문자열 로그 / jsonPayload: 구조화 로그(앱이 JSON 으로 남긴 로그) — 객체를 JSON 문자열로 받는다
# 파티션은 partition projection 으로 계산한다 — 크롤러·MSCK REPAIR 로 등록할 필요가 없다
#   log: injected — 쿼리 WHERE 에 log = '<로그 이름>' 이 꼭 있어야 한다 (로그 이름 목록을 미리 몰라도 된다)
#   dt : 날짜 'yyyy/MM/dd' (UTC — sink 가 UTC 날짜 폴더에 쓴다)
resource "aws_glue_catalog_table" "gcp_logs" {
  name          = "gcp_logs"
  database_name = aws_glue_catalog_database.dr_archive.name
  description   = "GCP DR 기간 Cloud Logging 로그 (S3 gcp-logs/, #448)"
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "EXTERNAL"                  = "TRUE"
    "classification"            = "json"
    "projection.enabled"        = "true"
    "projection.log.type"       = "injected"
    "projection.dt.type"        = "date"
    "projection.dt.format"      = "yyyy/MM/dd"
    "projection.dt.range"       = "2026/12/01,NOW"
    "projection.dt.interval"    = "1"
    "projection.dt.unit"        = "DAYS"
    "storage.location.template" = "s3://${aws_s3_bucket.dr_archive.bucket}/gcp-logs/$${log}/$${dt}/"
  }

  partition_keys {
    name    = "log"
    type    = "string"
    comment = "로그 이름 = S3 경로 (예: cloudsql.googleapis.com/postgres.log, stdout)"
  }
  partition_keys {
    name    = "dt"
    type    = "string"
    comment = "UTC 날짜 yyyy/MM/dd"
  }

  storage_descriptor {
    location      = "s3://${aws_s3_bucket.dr_archive.bucket}/gcp-logs/"
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"

    ser_de_info {
      serialization_library = "org.openx.data.jsonserde.JsonSerDe"
      parameters = {
        "ignore.malformed.json" = "true" # 깨진 줄 하나 때문에 쿼리 전체가 실패하지 않게
      }
    }

    columns {
      name = "logname"
      type = "string"
    }
    columns {
      name = "timestamp"
      type = "string"
    }
    columns {
      name = "receivetimestamp"
      type = "string"
    }
    columns {
      name = "severity"
      type = "string"
    }
    columns {
      name = "insertid"
      type = "string"
    }
    columns {
      name = "resource"
      type = "struct<type:string,labels:map<string,string>>"
    }
    columns {
      name = "labels"
      type = "map<string,string>"
    }
    columns {
      name = "textpayload"
      type = "string"
    }
    columns {
      name = "jsonpayload"
      type = "string"
    }
    columns {
      name = "trace"
      type = "string"
    }
  }
}
