variable "name" {
  description = "이름 접두사 (예: point-prod)"
  type        = string
}

variable "region" {
  description = "서브넷이 있는 AWS 리전 (서브넷 ARN 조립용)"
  type        = string
}

variable "subnet_groups" {
  description = "차단할 서브넷 ID 를 계층별로 (예: public·app·data). 리전 장애 재현이므로 전부 넣는다. FIS 제약으로 계층당 5개까지"
  type        = map(list(string))
  validation {
    condition     = length(var.subnet_groups) > 0 && alltrue([for ids in values(var.subnet_groups) : length(ids) >= 1 && length(ids) <= 5])
    error_message = "subnet_groups 는 1개 이상, 계층마다 서브넷 1~5개 (FIS target 당 resource_arns 최대 5)."
  }
}

variable "duration" {
  description = "차단 시간 (ISO 8601, FIS 허용 범위 PT1M~PT12H). 끝나면 FIS 가 원래 NACL 로 되돌린다"
  type        = string
  default     = "PT60M"
  validation {
    condition     = can(regex("^PT([1-9][0-9]*M|([1-9]|1[0-2])H)$", var.duration))
    error_message = "duration 은 PT<분>M 또는 PT<1~12>H 형식."
  }
}

variable "tags" {
  description = "공통 태그"
  type        = map(string)
  default     = {}
}
