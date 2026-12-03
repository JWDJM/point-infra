# modules/aws/rds

RDS for PostgreSQL 16 (ADR-0013): 파라미터 그룹(논리 복제·force_ssl·pg_cron·max_slot_wal_keep_size, ADR-0020), KMS, Secrets Manager 관리 마스터 비밀번호, sg-rds(Cloud SQL 대역 5432), postgresql 로그 → CloudWatch Logs(`/aws/rds/instance/<name>-pg/postgresql`, 느린 쿼리 `log_min_duration_statement_ms` 기본 1초·락 대기, 바인드 파라미터 값은 남기지 않음, 보관 `log_retention_days` 기본 7일). 계층 분리 구조에서는 `allowed_security_group_ids = []`, 노드 SG 규칙은 cluster 계층이 추가.

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
