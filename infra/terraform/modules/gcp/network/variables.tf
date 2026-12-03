# 입력 변수 정의
variable "name" {
  type        = string
  description = "리소스 이름 접두어 (예: point-dr)"
}

variable "region" {
  type        = string
  description = "서브넷·Router·NAT 를 만들 리전 (서울: asia-northeast3)"
}

variable "subnet_cidr" {
  type = string
  validation {
    condition     = can(cidrhost(var.subnet_cidr, 0))
    error_message = "subnet_cidr 는 유효한 CIDR 대역이어야 합니다."
  }
  description = "노드용 서브넷 대역 (팀 설계: 10.20.0.0/20)"
}

variable "pods_cidr" {
  type = string
  validation {
    condition     = can(cidrhost(var.pods_cidr, 0))
    error_message = "pods_cidr 는 유효한 CIDR 대역이어야 합니다."
  }
  description = "GKE 파드용 보조 대역 (팀 설계: 10.24.0.0/14)"
}

variable "services_cidr" {
  type = string
  validation {
    condition     = can(cidrhost(var.services_cidr, 0))
    error_message = "services_cidr 는 유효한 CIDR 대역이어야 합니다."
  }
  description = "GKE 서비스용 보조 대역 (팀 설계: 10.28.0.0/20)"
}

variable "psa_cidr" {
  type = string
  validation {
    condition     = can(cidrhost(var.psa_cidr, 0))
    error_message = "psa_cidr 는 유효한 CIDR 대역이어야 합니다."
  }
  description = "Private Service Access 대역 — Cloud SQL 사설 IP 가 여기서 나온다 (팀 설계: 10.30.0.0/20)"
}

variable "router_asn" {
  type        = number
  description = "Cloud Router BGP ASN (사설 ASN 64512~65534). AWS VGW 기본 64512 와 달라야 한다"
}

variable "labels" {
  type        = map(string)
  description = "리소스 라벨"
  default     = {}
}
