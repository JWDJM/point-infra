variable "name" {
  description = "리소스 이름 접두사 (point-<env>). 버킷 이름 = <name>-log-archive-<계정 ID>"
  type        = string
}

variable "object_lock_days" {
  description = "Object Lock GOVERNANCE 기본 보존 일수 — 이 기간 동안 일반 사용자·CI 는 객체를 지우거나 덮어쓸 수 없다. dev 1 (전달 호환성 시험), prod 365. null 이면 Object Lock 을 켜지 않는다 (ALB 로그 버킷, #461) — 버킷 생성 때만 정할 수 있다"
  type        = number
  default     = null

  validation {
    condition     = var.object_lock_days == null || try(var.object_lock_days >= 1, false)
    error_message = "object_lock_days 는 null 또는 1 이상 (Object Lock 최소 보존 1일)."
  }
}

variable "bucket_name" {
  description = "버킷 이름을 직접 정한다 (null 이면 <name>-log-archive-<계정 ID>). k8s 매니페스트에 이름을 적어야 하는 버킷은 계정 ID 없는 이름을 쓴다 (ALB, #461)"
  type        = string
  default     = null
}

variable "allow_elb_log_delivery" {
  description = "ALB 접근 로그 전달(logdelivery.elasticloadbalancing.amazonaws.com)이 AWSLogs/<계정 ID>/ 에 쓰는 것을 허용 (#461)"
  type        = bool
  default     = false
}

variable "expiration_days" {
  description = "이 일수가 지난 객체를 지운다. object_lock_days 이상이어야 한다 (보존 기간 안에는 수명 주기도 지우지 못한다)"
  type        = number

  validation {
    condition     = var.object_lock_days == null || try(var.expiration_days >= var.object_lock_days, false)
    error_message = "expiration_days 는 object_lock_days 이상이어야 한다."
  }
}

variable "glacier_ir_after_days" {
  description = "이 일수 뒤 Glacier Instant Retrieval 로 옮긴다 (Athena 로 바로 조회 가능한 가장 싼 등급). null 이면 옮기지 않는다 (짧게 보관하는 dev)"
  type        = number
  default     = null
}

variable "allow_aws_log_delivery" {
  description = "AWS 로그 전달 서비스(delivery.logs.amazonaws.com — VPC Flow Logs·Route 53 Resolver 쿼리 로그 등)가 AWSLogs/<계정 ID>/ 에 쓰는 것을 허용 (#459)"
  type        = bool
  default     = false
}

variable "cloudtrail_trail_name" {
  description = "이 버킷에 쓸 CloudTrail trail 이름 — 지정하면 그 trail 만 AWSLogs/<계정 ID>/ 에 쓸 수 있게 버킷 정책에 허용한다 (#460). null 이면 허용하지 않는다"
  type        = string
  default     = null
}

variable "extra_policy_documents" {
  description = "버킷 정책에 합칠 추가 문서(JSON) — 서비스별 로그 전달 허용 (Flow Logs·CloudTrail·ELB 등, #459~#461 에서 추가)"
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}
