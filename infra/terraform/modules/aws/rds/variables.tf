variable "name" {
  description = "리소스 이름 접두사 (예: point-main)"
  type        = string
}

variable "vpc_id" {
  description = "RDS 보안 그룹을 만들 VPC"
  type        = string
}

variable "db_subnet_group" {
  description = "Private-Data 서브넷 DB subnet group 이름 (vpc 모듈 출력)"
  type        = string
}

variable "allowed_security_group_ids" {
  description = "5432 접속을 허용할 보안 그룹. 계층 분리 구조(ADR-0023)에서는 [] 로 두고 cluster 계층이 노드 SG 규칙을 추가한다"
  type        = list(string)
}

variable "replication_source_cidrs" {
  description = "논리 복제 구독자(GCP Cloud SQL Private IP 대역, HA VPN 경유)의 5432 접속 허용 대역 — network-design §1·§4, ADR-0020"
  type        = list(string)
  default     = ["10.30.0.0/20"]
}

variable "engine_version" {
  description = "PostgreSQL 버전 (16.x 고정 — ADR-0013, Decision Lock)"
  type        = string
  default     = "16.16" # 16.4 는 더 이상 제공되지 않는다 (2026-11-29 KST ap-northeast-2 기준 16.11~16.16)
}

variable "instance_class" {
  description = "인스턴스 클래스"
  type        = string
  default     = "db.t4g.medium"
}

variable "multi_az" {
  description = "Multi-AZ (동기 스탠바이, 리전 내 장애 조치 1~2분 — ADR-0013). 운영은 true"
  type        = bool
  default     = true
}

variable "allocated_storage_gb" {
  description = "초기 스토리지 (GB, gp3)"
  type        = number
  default     = 50 # observability.md §4 "Replication Slot 비대 > 10GB" (기본 상한 20GB 의 50%)
}

variable "max_allocated_storage_gb" {
  description = "스토리지 자동 확장 상한 (GB). slot 이 WAL 을 붙잡는 경우의 완충 — max_slot_wal_keep_size 보다 충분히 크게"
  type        = number
  default     = 200
}

variable "max_slot_wal_keep_size_mb" {
  description = "복제 slot 이 붙잡을 수 있는 WAL 상한 (MB). 넘으면 slot 무효화 → Cloud SQL 구독 재생성 필요 (ADR-0020). 값은 RPO 와 디스크 여유를 보고 조정"
  type        = number
  default     = 20480
}

variable "backup_retention_days" {
  description = "자동 백업 보존 기간 (일)"
  type        = number
  default     = 7
}

variable "log_min_duration_statement_ms" {
  description = "이 시간(ms)보다 오래 걸린 쿼리를 postgresql 로그에 남긴다. -1 이면 끔 (#140)"
  type        = number
  default     = 1000
}

variable "log_retention_days" {
  description = "CloudWatch Logs 로 내보낸 postgresql 로그 보관 기간 (일)"
  type        = number
  default     = 7
}

variable "monitoring_interval_seconds" {
  description = "Enhanced Monitoring 수집 간격 (초, 1·5·10·15·30·60). 짧을수록 RDSOSMetrics 로그 비용이 늘어난다 (#329)"
  type        = number
  default     = 60

  validation {
    condition     = contains([1, 5, 10, 15, 30, 60], var.monitoring_interval_seconds)
    error_message = "monitoring_interval_seconds 는 1, 5, 10, 15, 30, 60 중 하나 (0 으로 끄지 않는다 — CKV_AWS_118)."
  }
}

variable "apply_immediately" {
  description = "true 면 instance class·파라미터 변경을 유지 관리 기간을 기다리지 않고 바로 적용한다 (Multi-AZ 면 failover 1~2분 끊김). 평소 false"
  type        = bool
  default     = false
}

variable "performance_insights_enabled" {
  description = "Performance Insights (DB Load · wait event · SQL 별, 1초 단위). 켜고 끌 때 downtime·reboot 없음. 부하 테스트에서 1분 평균 CPU 로 안 보이는 순간 대기를 보려고 prod 에서 켠다 (#372)"
  type        = bool
  default     = false
}

variable "performance_insights_retention_days" {
  description = "Performance Insights 보존 기간 (일). 7 = 기본값(무료 구간)"
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "삭제 보호. 켜면 destroy 전 최종 스냅샷도 남긴다"
  type        = bool
  default     = false
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}

# ── CloudWatch 알람 (#140) ──────────────────────────────────────────────────
variable "alarm_topic_arn" {
  description = "알람을 보낼 SNS 토픽 ARN (modules/aws/alerting). null 이면 알람을 만들지 않는다"
  type        = string
  default     = null
}

variable "alarm_free_storage_gb" {
  description = "남은 디스크(FreeStorageSpace)가 이 값(GB) 아래면 알람"
  type        = number
  default     = 5
}

variable "alarm_cpu_percent" {
  description = "CPU 사용률(%)이 10분 동안 이 값을 넘으면 알람"
  type        = number
  default     = 80
}

variable "alarm_connections" {
  description = "접속 수(DatabaseConnections)가 10분 동안 이 값을 넘으면 알람. max_connections(인스턴스 메모리로 정해짐)의 약 80% 로 넣는다"
  type        = number
  default     = 100
}

variable "alarm_slot_lag_percent" {
  description = "복제 slot 이 붙잡은 WAL(OldestReplicationSlotLag)이 max_slot_wal_keep_size 의 이 비율(%)을 넘으면 알람"
  type        = number
  default     = 50 # observability.md §4 "Replication Slot 비대 > 10GB" (기본 상한 20GB 의 50%)
}
