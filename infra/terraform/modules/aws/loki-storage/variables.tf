variable "name" {
  description = "리소스 이름 접두사 (point-<env>). 버킷 이름 = <name>-loki-<계정 ID>"
  type        = string
}

variable "retention_days" {
  description = "S3 수명 주기 안전망 — 이 일수가 지난 객체를 지운다. Loki 자체 보관(7일, k8s/platform/monitoring/loki/values.yaml)보다 길게"
  type        = number
  default     = 14
}

variable "force_destroy" {
  description = "destroy 할 때 버킷 안의 로그까지 지울지. dev 는 true (재생성 편의), prod 는 false"
  type        = bool
  default     = false
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}
