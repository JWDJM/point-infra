# 입력 변수 정의
variable "project_id" {
  type        = string
  description = "GCP 프로젝트 ID (Workload Identity pool 구성에 사용 — envs 에서 주입, data.google_project 자가조회는 plan 단계 null 문제로 쓰지 않는다)"
}

variable "name" {
  type        = string
  description = "클러스터 이름"
}

variable "zone" {
  type        = string
  description = "zonal 클러스터 위치 (예: asia-northeast3-a). 컨트롤 플레인·노드가 이 zone 에"
}

variable "network" {
  type        = string
  description = "VPC 이름 (network 모듈 출력)"
}

variable "subnetwork" {
  type        = string
  description = "노드 서브넷 이름"
}

variable "pods_range_name" {
  type        = string
  description = "파드용 보조 대역 이름"
}

variable "services_range_name" {
  type        = string
  description = "서비스용 보조 대역 이름"
}

variable "master_ipv4_cidr" {
  type = string
  validation {
    condition     = can(cidrhost(var.master_ipv4_cidr, 0))
    error_message = "master_ipv4_cidr 는 유효한 CIDR 이어야 합니다"
  }
  description = "컨트롤 플레인 전용 /28 (VPC·보조 대역과 겹치면 안 됨)"
}

variable "machine_type" {
  type        = string
  description = "노드 머신 타입"
}

variable "node_count" {
  type        = number
  description = "노드 수"
}

variable "labels" {
  type        = map(string)
  description = "리소스 라벨"
  default     = {}
}

variable "node_service_account" {
  type        = string
  description = "노드 풀이 쓸 SA email(gcp-dr-standby의 gke-node.tf)"
}
