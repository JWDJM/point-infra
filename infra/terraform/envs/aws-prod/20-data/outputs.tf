# 30-cluster 가 읽는 값 + 운영자가 비밀값을 넣을 때 쓰는 값. 비밀값 자체는 없다

output "rds_endpoint" {
  description = "RDS 호스트 (DB_URL)"
  value       = module.rds.endpoint
}

output "rds_security_group_id" {
  description = "sg-rds"
  value       = module.rds.security_group_id
}

output "rds_master_secret_arn" {
  description = "RDS 관리 마스터 비밀 ARN (값은 state 에 없음)"
  value       = module.rds.master_secret_arn
}

output "redis_primary_endpoint" {
  description = "Redis primary (REDIS_HOST)"
  value       = module.redis.primary_endpoint
}

output "redis_security_group_id" {
  description = "sg-redis"
  value       = module.redis.security_group_id
}

output "app_secret_arns" {
  description = "앱 비밀 칸 ARN"
  value       = module.app_secrets.arns
}

output "app_secret_names" {
  description = "앱 비밀 칸 이름"
  value       = module.app_secrets.names
}

output "loki_bucket_name" {
  description = "Loki 버킷 이름 (30-cluster 가 Loki Application 에 넣는다)"
  value       = module.loki_storage.bucket_name
}

output "loki_bucket_arn" {
  description = "Loki 버킷 ARN (30-cluster 의 Loki Pod Identity 정책)"
  value       = module.loki_storage.bucket_arn
}

output "alerts_topic_arn" {
  description = "AWS 알림 SNS 토픽 ARN (CloudWatch 알람·Budgets·Backup 알림 대상)"
  value       = module.alerting.topic_arn
}

output "dr_archive_bucket_name" {
  description = "DR 로그·지표 S3 아카이브 버킷 이름 (#448 이관 워크플로·Athena)"
  value       = aws_s3_bucket.dr_archive.bucket
}

output "dr_archive_bucket_arn" {
  description = "DR 로그·지표 S3 아카이브 버킷 ARN (#448 이관 워크플로·Athena 권한)"
  value       = aws_s3_bucket.dr_archive.arn
}

output "dr_archive_athena_workgroup" {
  description = "DR 아카이브 조회 Athena 워크그룹 이름 (#455)"
  value       = aws_athena_workgroup.dr_archive.name
}

output "dr_archive_glue_database" {
  description = "DR 아카이브 Glue 데이터베이스 이름 — 테이블 gcp_logs (#455)"
  value       = aws_glue_catalog_database.dr_archive.name
}

output "log_archive_bucket_name" {
  description = "AWS 로그 아카이브 버킷 이름 (#458) — 로그 전달 대상·Athena 테이블 위치"
  value       = module.log_archive.bucket_name
}

output "log_archive_bucket_arn" {
  description = "AWS 로그 아카이브 버킷 ARN (#458) — Firehose 역할·Athena 권한"
  value       = module.log_archive.bucket_arn
}

output "audit_trail_arn" {
  description = "계정 감사 trail ARN — 쓰기 관리 이벤트만, 로그 아카이브 S3 (#460)"
  value       = aws_cloudtrail.audit.arn
}

output "alb_logs_bucket_name" {
  description = "ALB 접근 로그 버킷 이름 (#461) — k8s Gateway access_logs.s3.bucket·Athena 테이블 위치"
  value       = module.alb_logs.bucket_name
}

output "rds_logs_delivery_stream_arn" {
  description = "RDS postgresql 로그 → S3 Firehose 전달 스트림 ARN (#463)"
  value       = module.rds_logs.delivery_stream_arn
}

output "log_athena_workgroup" {
  description = "AWS 로그 조회 Athena 워크그룹 (#465)"
  value       = module.log_athena.workgroup_name
}

output "log_athena_database" {
  description = "AWS 로그 조회 Glue 데이터베이스 (#465)"
  value       = module.log_athena.database_name
}
