variable "name" {
  description = "리소스 이름 접두사 (예: point-prod). 워크그룹 <name>-logs, Glue DB <name>_logs('-' 는 '_')"
  type        = string
}

variable "log_archive_bucket" {
  description = "로그 아카이브 버킷 이름 (modules/aws/log-archive) — Flow Logs·DNS·CloudTrail·cwlogs/"
  type        = string
}

variable "alb_logs_bucket" {
  description = "ALB 접근 로그 버킷 이름 (point-platform-<env>-alb-logs)"
  type        = string
}

variable "vpc_id" {
  description = "DNS 쿼리 로그 경로에 들어가는 VPC ID (AWSLogs/<계정 ID>/vpcdnsquerylogs/<vpc-id>/)"
  type        = string
}

variable "cloudtrail_enabled" {
  description = "cloudtrail 테이블을 만들지 — 계정 감사 trail 이 이 버킷에 쓰는 환경만 (prod, #460)"
  type        = bool
  default     = false
}

variable "cloudtrail_regions" {
  description = "cloudtrail 테이블에서 조회할 리전 폴더. IAM 같은 전역 서비스 이벤트는 us-east-1 폴더에 쌓인다"
  type        = list(string)
  default     = ["ap-northeast-2", "us-east-1"]
}

variable "cwlogs_sources" {
  description = "cwlogs 테이블의 source 값 = 로그 아카이브 cwlogs/<source>/ (modules/aws/log-firehose 의 prefix)"
  type        = list(string)
  default     = ["rds", "waf", "eks"]
}

variable "projection_start_date" {
  description = "partition projection 시작 날짜 (yyyy/MM/dd, UTC) — 로그 보관을 시작한 날"
  type        = string
  default     = "2026/12/01"
}

variable "bytes_scanned_cutoff_gb" {
  description = "쿼리 한 번에 스캔할 수 있는 최대 GB (Athena 는 스캔량 과금)"
  type        = number
  default     = 10
}

variable "results_expiration_days" {
  description = "쿼리 결과 보관 기간(일) — 결과에 로그 원문이 들어간다"
  type        = number
  default     = 30
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
}
