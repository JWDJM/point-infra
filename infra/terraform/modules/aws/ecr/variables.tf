variable "name" {
  description = "Name 태그 접두사 (예: point-ecr)"
  type        = string
}

variable "repositories" {
  description = "리포지토리 이름. k8s overlays 의 images newName(<계정>.dkr.ecr.<리전>.amazonaws.com/<이름>)과 같아야 한다"
  type        = set(string)
}

variable "keep_last" {
  description = "리포지토리마다 남길 최근 이미지 수"
  type        = number
  default     = 30
}

variable "force_delete" {
  description = "true = 이미지가 남아 있어도 destroy 가능. 기본 false (실수 삭제 방지)"
  type        = bool
  default     = false
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}
