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

variable "gcp_dr_cert_dns_auth" {
  description = "GCP DR 인증서 DNS 인증 CNAME. 값은 gcp-dr-standby 의 output dr_cert_dns_auth_record 에서 가져옴 (#282)"
  type        = object({ name = string, data = string })
  default = {
    name = "_acme-challenge.alliwant.store."
    data = "f5758a29-4c3c-4d25-9344-31fe98c3ddbd.7.authorize.certificatemanager.goog."
  }
}

variable "query_log_retention_days" {
  description = "Route 53 쿼리 로그 보존 기간(일). WAF prod 로그와 같은 30일"
  type        = number
  default     = 30
}
