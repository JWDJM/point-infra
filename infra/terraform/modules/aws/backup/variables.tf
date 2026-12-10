variable "name" {
  description = "이름 접두사 (예: point-prod)"
  type        = string
}

variable "schedule" {
  description = "백업 cron (UTC). 기본 매일 17:00 UTC = 02:00 KST"
  type        = string
  default     = "cron(0 17 * * ? *)"
}

variable "retention_days" {
  description = "일간 복구 지점 보관 일수"
  type        = number
  default     = 35
}

variable "monthly_schedule" {
  description = "월간 백업 cron (UTC). 기본 매월 말일 17:00 UTC = 매월 1일 02:00 KST"
  type        = string
  default     = "cron(0 17 L * ? *)"
}

variable "monthly_retention_days" {
  description = "월간 복구 지점 보관 일수 (기본 1년)"
  type        = number
  default     = 365
}

variable "resource_arn_patterns" {
  description = "대상 리소스 종류 (ARN 패턴). 기본은 RDS DB 인스턴스만"
  type        = list(string)
  default     = ["arn:aws:rds:*:*:db:*"]
}

variable "selection_tags" {
  description = "이 태그를 모두 가진 리소스만 백업 (공용 계정이라 project 태그를 함께 건다)"
  type        = map(string)
}

variable "tags" {
  description = "공통 태그"
  type        = map(string)
  default     = {}
}

variable "alert_topic_arn" {
  description = "백업 작업 실패(FAILED·ABORTED·EXPIRED) 알림을 보낼 SNS 토픽 ARN (modules/aws/alerting). null 이면 만들지 않는다 (#419)"
  type        = string
  default     = null
}
