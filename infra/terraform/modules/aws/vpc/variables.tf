variable "name" {
  description = "리소스 이름 접두사 (point-<env>)"
  type        = string
}

variable "cluster_name" {
  description = "EKS 클러스터 이름 (point-<env>-eks). 서브넷 karpenter.sh/discovery 태그에 쓴다"
  type        = string
}

variable "region" {
  description = "AWS 리전 (S3 엔드포인트 서비스 이름)"
  type        = string
}

variable "cidr" {
  description = "VPC CIDR (network-design §1)"
  type        = string
}

variable "azs" {
  description = "가용 영역 3개"
  type        = list(string)
}

variable "public_subnets" {
  description = "Public 서브넷 (ALB, NAT)"
  type        = list(string)
}

variable "app_subnets" {
  description = "Private-App 서브넷 (EKS 노드·파드, /19)"
  type        = list(string)
}

variable "data_subnets" {
  description = "Private-Data 서브넷 (RDS, Redis)"
  type        = list(string)
}

variable "single_nat_gateway" {
  description = "true = NAT 1개 (비용 절감, dev), false = AZ별 NAT (prod)"
  type        = bool
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}

variable "enable_private_endpoints" {
  description = "Interface 엔드포인트 5개 + S3 Gateway 엔드포인트 정책을 켠다 (#256). 모듈 변경은 CI 가 dev·prod 를 함께 apply 하므로 환경마다 따로 켠다 — dev 확인 후 prod"
  type        = bool
  default     = false
}

variable "interface_endpoint_subnet_count" {
  description = "Interface VPC 엔드포인트 ENI 를 둘 App 서브넷 수(1~3) — 엔드포인트 × AZ 마다 시간 요금. dev 1, prod 3 (#256)"
  type        = number
  default     = 3

  validation {
    condition     = var.interface_endpoint_subnet_count >= 1 && var.interface_endpoint_subnet_count <= 3
    error_message = "interface_endpoint_subnet_count 는 1~3 이어야 한다."
  }
}

variable "flow_log_retention_days" {
  description = "VPC Flow Logs CloudWatch 로그 그룹 보존 기간(일) — dev 14, prod 30 (#252)"
  type        = number
  default     = 14
}

variable "dns_firewall_mode" {
  description = "Route 53 Resolver DNS Firewall — 허용 목록 밖 도메인 처리: off(없음) / alert(쿼리 로그에 기록만) / block(NODATA 응답). dev alert → block 확인 후 prod (#255)"
  type        = string
  default     = "off"

  validation {
    condition     = contains(["off", "alert", "block"], var.dns_firewall_mode)
    error_message = "dns_firewall_mode 는 off, alert, block 중 하나여야 한다."
  }
}

variable "dns_firewall_extra_domains" {
  description = "모듈 기본 허용 목록(dns_firewall.tf)에 더할 도메인 — 환경에만 필요한 것. \"*.x\" 는 x 의 하위 도메인만 맞는다 (#255)"
  type        = list(string)
  default     = []
}

variable "dns_query_log_retention_days" {
  description = "Resolver 쿼리 로그 CloudWatch 로그 그룹 보존 기간(일) — 모든 DNS 질의가 쌓이므로 짧게 (#255)"
  type        = number
  default     = 7
}

variable "enable_vpn_gateway" {
  description = "GCP DR HA VPN을 받을 VGW 생성 + App, Data 라우트 전파(prod 만, #264)"
  type        = bool
  default     = false
}

variable "vpn_amazon_side_asn" {
  description = "VGW 의 AWS 쪽 BGP ASN — GCP Cloud Router 64514 와 달라야 한다 (network-design §3)"
  type        = string
  default     = "64512"
}

variable "log_archive_to_s3" {
  description = "VPC Flow Logs·Resolver 쿼리 로그를 로그 아카이브 S3(<name>-log-archive-<계정 ID>, 20-data modules/aws/log-archive)에도 보낸다. CloudWatch 전달은 그대로 (#459)"
  type        = bool
  default     = false
}
