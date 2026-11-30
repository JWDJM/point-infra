variable "cluster_name" {
  description = "EKS 클러스터 이름 (point-<env>-eks)"
  type        = string
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}
