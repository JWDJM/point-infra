variable "name" {
  description = "이름 접두사 (예: point-prod)"
  type        = string
}

variable "env" {
  description = "환경 이름 (dev | prod) — 서버 안 도구 기본값에 쓴다"
  type        = string
}

variable "region" {
  description = "AWS 리전"
  type        = string
}

variable "vpc_id" {
  description = "서버를 둘 VPC (EKS 와 같은 VPC 여야 private 엔드포인트에 닿는다)"
  type        = string
}

variable "subnet_id" {
  description = "Private-App 서브넷 하나 (Public IP 없음, NAT 로 밖에 나간다)"
  type        = string
}

variable "state_bucket" {
  description = "Terraform state 버킷 이름 (가드레일 deny 대상, 서버의 init 기본값)"
  type        = string
}

variable "git_repo_url" {
  description = "Terraform 코드를 받을 레포 (main 기준으로만 apply)"
  type        = string
  default     = "https://github.com/JWDJM/point-infra.git"
}

variable "instance_type" {
  description = "인스턴스 타입 (Terraform·kubectl 만 돌린다)"
  type        = string
  default     = "t3.small"
}

variable "root_volume_size" {
  description = "루트 볼륨 GiB (provider·모듈 캐시)"
  type        = number
  default     = 20
}

variable "terraform_version" {
  description = "설치할 Terraform 버전 (versions.tf 의 required_version 을 만족해야 한다)"
  type        = string
  default     = "1.17.2"
}

variable "kubectl_version" {
  description = "설치할 kubectl 버전 (EKS 버전 ±1)"
  type        = string
  default     = "1.37.2"
}

variable "helm_version" {
  description = "설치할 Helm 버전"
  type        = string
  default     = "4.3.2"
}

variable "tags" {
  description = "공통 태그"
  type        = map(string)
  default     = {}
}
