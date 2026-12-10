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

# --- DR DNS 전환 (ADR-0016 ①, #279) ---
variable "dr_dns_failover_enabled" {
  description = "true 면 prod 주소를 Failover 레코드(Primary = AWS ALB + 깃발 헬스체크, Secondary = GCP dr-ingress-ip)로 만든다. 켜는 apply 에서 기존 단순 레코드를 지우고 다시 만들어 잠깐 접속이 끊길 수 있다 — 헬스체크 point-dr-dns-flag 가 Healthy 인 것을 확인한 뒤 켠다"
  type        = bool
  default     = true # 깃발 aws·헬스체크 Healthy 확인 후 켬 (2026-12-10 KST, #279)
}

variable "gcp_dr_ingress_ip" {
  description = "Secondary 레코드가 가리킬 GCP DR Global Static IP. gcp-dr-standby output ingress_ip (dr-ingress-ip, prevent_destroy — #281)"
  type        = string
  default     = "136.81.108.104"
}

variable "gcp_dr_dns_flag_path" {
  description = "헬스체크가 읽는 깃발 경로 (호스트 storage.googleapis.com). gcp-dr-standby 의 dns-flag.tf 버킷/객체 — output dr_dns_flag_url"
  type        = string
  default     = "/point-platform-dr-dns-flag/dr-flag"
}
