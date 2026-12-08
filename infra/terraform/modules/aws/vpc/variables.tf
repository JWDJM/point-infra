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

variable "flow_log_retention_days" {
  description = "VPC Flow Logs CloudWatch 로그 그룹 보존 기간(일) — dev 14, prod 30 (#252)"
  type        = number
  default     = 14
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
