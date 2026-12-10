variable "name" {
  description = "리소스 이름 접두사 (point-<env>)"
  type        = string
}

variable "vpc_id" {
  description = "sg-redis 를 만들 VPC"
  type        = string
}

variable "subnet_ids" {
  description = "Private-Data 서브넷 ID"
  type        = list(string)
}

variable "engine_version" {
  description = "Valkey 버전 (data-architecture 기준 7.2). 확인: aws elasticache describe-cache-engine-versions --engine valkey"
  type        = string
  default     = "7.2"
}

variable "parameter_group_name" {
  description = "파라미터 그룹 (engine_version 과 같은 계열)"
  type        = string
  default     = "default.valkey7"
}

variable "node_type" {
  description = "노드 타입"
  type        = string
}

variable "num_cache_clusters" {
  description = "노드 수 (primary 포함). Multi-AZ 는 2 이상"
  type        = number
}

variable "multi_az" {
  description = "Multi-AZ + 자동 장애 조치 (ADR-0019: 운영 필수)"
  type        = bool
}

variable "transit_encryption_enabled" {
  description = "전송 암호화(TLS). 켜도 리소스는 교체되지 않는다(Valkey 7.2+). 처음 켤 때는 transit_encryption_mode = \"preferred\" 와 함께 (#197)"
  type        = bool
  default     = false
}

variable "transit_encryption_mode" {
  description = "TLS 전환 단계 — preferred: 평문·TLS 둘 다 받음(앱 전환 중), required: TLS 만. 기존 리소스는 preferred apply 후 다음 apply 에서 required (#197). transit_encryption_enabled = false 면 무시"
  type        = string
  default     = null

  validation {
    condition     = var.transit_encryption_mode == null || contains(["preferred", "required"], coalesce(var.transit_encryption_mode, "x"))
    error_message = "transit_encryption_mode 는 null, \"preferred\", \"required\" 중 하나여야 한다."
  }
}

variable "snapshot_retention_days" {
  description = "스냅샷 보존 일수 (0 = 백업 없음)"
  type        = number
}

variable "apply_immediately" {
  description = "변경을 즉시 적용 (false = 유지 관리 기간)"
  type        = bool
  default     = false
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}

variable "alarm_topic_arn" {
  description = "알람을 보낼 SNS 토픽 ARN (modules/aws/alerting). null 이면 알람을 만들지 않는다 (#415)"
  type        = string
  default     = null
}

variable "alarm_memory_percent" {
  description = "메모리 사용률(DatabaseMemoryUsagePercentage, %)이 10분 동안 이 값을 넘으면 알람"
  type        = number
  default     = 75 # observability.md §4
}

variable "alarm_cpu_percent" {
  description = "CPU 사용률(CPUUtilization, %)이 15분 동안 이 값을 넘으면 알람. vCPU 2개 이하 노드는 90 / vCPU 수 (AWS 권장)"
  type        = number
  default     = 45 # cache.t4g.small(vCPU 2) 기준
}
