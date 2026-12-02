variable "region" {
  description = "AWS 리전 (ALB 와 같은 리전)"
  type        = string
  default     = "ap-northeast-2"
}

variable "domain_name" {
  description = "Route 53 zone 이름 = prod 주소. dev 는 dev.<domain_name>"
  type        = string
  default     = "alliwant.store"
}
