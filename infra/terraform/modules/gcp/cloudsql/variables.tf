# 입력 변수 정의
variable "name" {
  type        = string
  description = "리소스 이름 접두어 (예: point-dr-pg)"
}
variable "region" {
  type        = string
  description = "리소스 위치 (서울: asia-northeast3)"
}
variable "network_id" {
  type        = string
  description = "VPC ID (network 모듈 출력)"
}
variable "psa_connection" {
  type        = string
  description = "Private Service Access 연결 이름 (network 모듈 출력)"
}
variable "database_version" {
  type        = string
  description = "Cloud SQL 엔진 버전"
}
variable "tier" {
  type        = string
  description = "Cloud SQL 인스턴스 머신 타입"
}
variable "disk_size_gb" {
  type        = number
  description = "Cloud SQL 인스턴스 디스크 크기 (GB)"
  validation {
    condition     = var.disk_size_gb >= 10
    error_message = "disk_size_gb 는 최소 10GB 이상이어야 합니다."
  }
}
variable "backup_retention_days" {
  type        = number
  description = "Cloud SQL 백업 보존 기간 (일)"
  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 365
    error_message = "backup_retention_days 는 최소 1일 이상, 최대 365일 이하이어야 합니다."
  }
}
variable "database_name" {
  type        = string
  description = "Cloud SQL 데이터베이스 이름"
}
variable "deletion_protection" {
  type        = bool
  description = "Cloud SQL 인스턴스 삭제 보호 여부"
}
variable "labels" {
  type        = map(string)
  description = "Cloud SQL 인스턴스 라벨 (key-value 쌍)"
  default     = {}
}
