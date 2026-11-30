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
  description = "전송 암호화(TLS). 앱의 Redis TLS 설정 전에는 false"
  type        = bool
  default     = false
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
