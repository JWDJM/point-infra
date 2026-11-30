variable "name" {
  description = "비밀 이름 접두사 (point-<env>)"
  type        = string
}

variable "secrets" {
  description = "비밀 칸 (키 = 서비스 이름, 값 = 설명)"
  type        = map(string)
}

variable "recovery_window_days" {
  description = "삭제 후 복구 가능 기간. 0 = 즉시 삭제 (같은 이름으로 바로 재생성 가능), 7~30 = 복구 가능"
  type        = number
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}
