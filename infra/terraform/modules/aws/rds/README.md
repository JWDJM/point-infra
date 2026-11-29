# modules/aws/rds

RDS for PostgreSQL 16 (ADR-0013): 파라미터 그룹(논리 복제·force_ssl·pg_cron·max_slot_wal_keep_size, ADR-0020), KMS, Secrets Manager 관리 마스터 비밀번호, sg-rds(Cloud SQL 대역 5432). 계층 분리 구조에서는 `allowed_security_group_ids = []`, 노드 SG 규칙은 cluster 계층이 추가.

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
