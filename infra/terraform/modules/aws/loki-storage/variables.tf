variable "name" {
  description = "리소스 이름 접두사 (point-<env>). 버킷 이름 = <name>-loki-<계정 ID>"
  type        = string
}

variable "retention_days" {
  description = "S3 수명 주기 안전망 — 이 일수가 지난 객체를 지운다. Loki 자체 보관(7일, k8s/platform/monitoring/loki/values.yaml)보다 길게"
  type        = number
  default     = 14
}

variable "noncurrent_retention_days" {
  description = "버전 관리로 남은 이전 버전(삭제·덮어쓴 객체)을 며칠 뒤 지울지. 실수 복구 기간 (#330)"
  type        = number
  default     = 7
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
