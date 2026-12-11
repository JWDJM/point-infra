variable "name" {
  description = "Firehose 전달 스트림 이름 (예: point-dev-rds-logs). IAM 역할·에러 로그 그룹 이름에도 쓴다"
  type        = string
}

variable "bucket_arn" {
  description = "로그를 쌓을 S3 버킷 ARN (modules/aws/log-archive 출력)"
  type        = string
}

variable "prefix" {
  description = "버킷 안 경로 접두어. / 로 끝난다 (예: cwlogs/rds/). 아래에 UTC 날짜 yyyy/MM/dd/ 가 붙는다"
  type        = string

  validation {
    condition     = endswith(var.prefix, "/") && !startswith(var.prefix, "/")
    error_message = "prefix 는 / 로 끝나고 / 로 시작하지 않아야 한다."
  }
}

variable "log_group_names" {
  description = "구독 필터를 붙일 CloudWatch 로그 그룹 이름 목록 (로그 그룹 하나에 구독 필터는 최대 2개)"
  type        = list(string)
}

variable "buffering_interval_seconds" {
  description = "S3 로 내보내기 전 모으는 최대 시간(초). 이 시간 또는 buffering_size_mb 중 먼저 찬 쪽에서 파일 하나"
  type        = number
  default     = 300
}

variable "buffering_size_mb" {
  description = "S3 로 내보내기 전 모으는 최대 크기(MB)"
  type        = number
  default     = 5
}

variable "error_log_retention_days" {
  description = "Firehose 전달 오류 로그(CloudWatch) 보관 기간(일)"
  type        = number
  default     = 30
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
}
