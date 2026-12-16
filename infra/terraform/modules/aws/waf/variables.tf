variable "name" {
  description = "리소스 이름 접두사 (예: point-prod). Web ACL 은 <name>-web-acl, 로그 그룹은 aws-waf-logs-<name>"
  type        = string
}

variable "alb_arn" {
  description = "Web ACL 을 연결할 Gateway ALB ARN. null 이면 Web ACL 만 만들고 연결하지 않는다 (ALB 가 아직 없을 때)"
  type        = string
  default     = null
}

variable "rule_actions" {
  description = <<-EOT
    규칙별 동작. "count" = 차단하지 않고 집계·로그만 (관찰), "block" = 차단.
    처음에는 모두 count 로 두고, 로그로 오탐이 없는 규칙부터 하나씩 block 으로 바꾼다 (오탐 위험 낮은 순: ip_reputation → known_bad_inputs → rate_limit → common).
      ip_reputation    = AWSManagedRulesAmazonIpReputationList
      known_bad_inputs = AWSManagedRulesKnownBadInputsRuleSet
      common           = AWSManagedRulesCommonRuleSet (common_count_rules 의 규칙은 block 이어도 count)
      sqli             = AWSManagedRulesSQLiRuleSet
      rate_limit       = IP 별 Rate-based 규칙 (전체 경로)
      rate_limit_auth  = IP 별 Rate-based 규칙 (POST /api/auth/login·signup 만)
      scanner_path     = 스캔 경로 탐지 규칙 (/.env, /.git, /actuator 등, 라벨 point:scanner-path)
    빠진 키는 count 다.
  EOT
  type = object({
    ip_reputation    = optional(string, "count")
    known_bad_inputs = optional(string, "count")
    common           = optional(string, "count")
    sqli             = optional(string, "count")
    rate_limit       = optional(string, "count")
    rate_limit_auth  = optional(string, "count")
    scanner_path     = optional(string, "count")
  })
  default = {}

  validation {
    condition     = alltrue([for k, v in var.rule_actions : contains(["count", "block"], v)])
    error_message = "rule_actions 의 값은 \"count\" 또는 \"block\" 이어야 한다."
  }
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

variable "rate_limit_auth" {
  description = "IP 하나가 rate_limit_window_sec 동안 인증 경로(POST /api/auth/login·signup)로 보낼 수 있는 요청 수. 최소 10"
  type        = number
  default     = 100

  validation {
    condition     = var.rate_limit_auth >= 10
    error_message = "rate_limit_auth 는 10 이상이어야 한다 (AWS WAF 최소값)."
  }
}

variable "common_count_rules" {
  description = "AWSManagedRulesCommonRuleSet 안에서 그룹이 block 이어도 count 로만 둘 규칙 이름 (오탐 확인된 규칙). 예: Grafana 저장 요청의 SizeRestrictions_BODY (#397)"
  type        = list(string)
  default     = ["SizeRestrictions_BODY"]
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
