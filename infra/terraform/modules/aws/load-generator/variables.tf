variable "name" {
  description = "이름 접두사 (예: point-prod)"
  type        = string
}

variable "region" {
  description = "AWS 리전 (서버 안 기본값)"
  type        = string
}

variable "vpc_id" {
  description = "부하 발생기를 둘 VPC"
  type        = string
}

variable "subnet_ids" {
  description = "Private-App 서브넷 목록 — 인스턴스를 번갈아 둔다 (AZ 분산 → NAT EIP 분산)"
  type        = list(string)
}

variable "instance_count" {
  description = "부하 발생기 대수. 평소 0, 부하 테스트 때만 늘린다 (#375)"
  type        = number
  default     = 0
  validation {
    condition     = var.instance_count >= 0 && var.instance_count <= 4
    error_message = "instance_count 는 0~4."
  }
}

variable "instance_type" {
  description = "인스턴스 타입 — 16 vCPU 로 1대에 약 1만 RPS 목표"
  type        = string
  default     = "c7i.4xlarge"
}

variable "root_volume_size" {
  description = "루트 볼륨 GiB (k6 결과 JSON 정도만 저장)"
  type        = number
  default     = 20
}

variable "k6_version" {
  description = "설치할 k6 버전 (팀장 PC 와 같게 — 결과 비교)"
  type        = string
  default     = "2.4.0"
}

variable "git_repo_url" {
  description = "k6 스크립트를 받을 레포 (load-test/k6)"
  type        = string
  default     = "https://github.com/JWDJM/point-infra.git"
}

variable "tags" {
  description = "공통 태그"
  type        = map(string)
  default     = {}
}
