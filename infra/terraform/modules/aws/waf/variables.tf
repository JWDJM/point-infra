variable "name" {
  description = "리소스 이름 접두사 (예: point-prod). Web ACL 은 <name>-web-acl, 로그 그룹은 aws-waf-logs-<name>"
  type        = string
}

variable "alb_arn" {
  description = "Web ACL 을 연결할 Gateway ALB ARN. null 이면 Web ACL 만 만들고 연결하지 않는다 (ALB 가 아직 없을 때)"
  type        = string
  default     = null
}

variable "count_only" {
  description = "true 면 관리형 규칙·Rate-based 규칙이 차단하지 않고 COUNT(관찰)만 한다. 오탐을 로그로 확인한 뒤 false(차단)로 바꾼다"
  type        = bool
  default     = true
}

variable "rate_limit" {
  description = "IP 하나가 rate_limit_window_sec 동안 보낼 수 있는 요청 수. 넘으면 그 IP 를 차단(또는 COUNT)한다. 최소 10"
  type        = number
  default     = 2000

  validation {
    condition     = var.rate_limit >= 10
    error_message = "rate_limit 은 10 이상이어야 한다 (AWS WAF 최소값)."
  }
}

variable "rate_limit_window_sec" {
  description = "Rate-based 규칙의 집계 구간(초). 60·120·300·600 만 가능"
  type        = number
  default     = 300

  validation {
    condition     = contains([60, 120, 300, 600], var.rate_limit_window_sec)
    error_message = "rate_limit_window_sec 은 60, 120, 300, 600 중 하나여야 한다."
  }
}

variable "log_retention_days" {
  description = "WAF 로그(CloudWatch Logs) 보존 기간(일)"
  type        = number
  default     = 30
}

variable "log_all_requests" {
  description = "true 면 모든 요청을 로그로 남긴다. false 면 규칙에 걸린 요청(BLOCK·COUNT)만 남겨 이벤트 폭주 때 로그 비용을 줄인다"
  type        = bool
  default     = false
}

variable "tags" {
  description = "리소스 태그 (provider default_tags 에 더해진다. env 는 여기서 환경 이름으로 덮어쓴다)"
  type        = map(string)
  default     = {}
}
