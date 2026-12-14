# modules/aws/rds

RDS for PostgreSQL 16 (ADR-0013): 파라미터 그룹(논리 복제·force_ssl·pg_cron·max_slot_wal_keep_size, ADR-0020), KMS, Secrets Manager 관리 마스터 비밀번호, sg-rds(Cloud SQL 대역 5432), postgresql 로그 → CloudWatch Logs(`/aws/rds/instance/<name>-pg/postgresql`, 느린 쿼리 `log_min_duration_statement_ms` 기본 1초·락 대기, 바인드 파라미터 값은 남기지 않음, 보관 `log_retention_days` 기본 7일). 계층 분리 구조에서는 `allowed_security_group_ids = []`, 노드 SG 규칙은 cluster 계층이 추가.

- KMS 키 정책은 AWS 기본 정책(계정 root 위임)과 같은 내용을 코드에 명시한다 (CKV2_AWS_64, #329)
- Enhanced Monitoring: `monitoring_interval_seconds` 기본 60초, 역할 `<name>-rds-monitoring`(`AmazonRDSEnhancedMonitoringRole`). 지표는 계정 공용 로그 그룹 `RDSOSMetrics` 로 간다 (#329)
- IAM DB 인증은 쓰지 않는다 — 앱은 서비스별 비밀번호 계정(`scripts/db/app-roles.sql`), 토큰 발급에 AWS SDK 가 필요해 DR(GCP)에서 같은 이미지가 돌지 못한다 (CKV_AWS_161 인라인 skip, #329)
- CloudWatch 알람 (`alarms.tf`, #140): `alarm_topic_arn` 을 주면 만든다 (null 이면 없음, dev 는 끔). 알림은 SNS → Slack (`modules/aws/alerting`, #355)
  | 알람 | 지표 | 기준 (변수, 기본값) |
  |---|---|---|
  | `<name>-rds-free-storage-low` P1 | FreeStorageSpace 최소 | `alarm_free_storage_gb` 5GB 미만, 5분 |
  | `<name>-rds-replication-slot-lag` P2 | OldestReplicationSlotLag 최대 | `max_slot_wal_keep_size` 의 `alarm_slot_lag_percent` 50%(기본 10GB) 초과, 5분 (slot 없으면 정상 처리) |
  | `<name>-rds-cpu-high` P2 | CPUUtilization 평균 | `alarm_cpu_percent` 80% 초과, 10분 |
  | `<name>-rds-connections-high` P2 | DatabaseConnections 최대 | `alarm_connections` 초과, 10분 — max_connections 의 약 80% 로 env 에서 지정 |
  - 수신 테스트: `aws cloudwatch set-alarm-state --alarm-name <알람> --state-value ALARM --state-reason test` (다음 평가 때 원래 상태로 돌아온다)
- Performance Insights: `performance_insights_enabled` (기본 끔, prod 만 켬 — 2026-12-13 부하 테스트 #372). 보존 `performance_insights_retention_days` 7일, RDS 와 같은 CMK 로 암호화. 켜고 끌 때 downtime·reboot 없음. dev(`db.t4g.micro`)는 끈 채로 둔다 (Checkov baseline `CKV_AWS_353`)

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
