# prod: 운영 — Multi-AZ, 삭제 보호, 백업 (ADR-0013, 0019)
# SG 는 인바운드 규칙 없이 만든다 → 30-cluster 가 "노드 SG → 5432 / 6379" 를 추가 (30 을 지우면 DB 가 다시 닫힌다)
module "rds" {
  source                     = "../../../modules/aws/rds" # RDS for PostgreSQL 16 (ADR-0013)
  name                       = local.name
  vpc_id                     = data.terraform_remote_state.network.outputs.vpc_id
  db_subnet_group            = data.terraform_remote_state.network.outputs.database_subnet_group
  allowed_security_group_ids = [] # 30-cluster 가 노드 SG 규칙을 추가
  # replication_source_cidrs 기본값 = GCP Cloud SQL 대역 10.30.0.0/20 (논리 복제 구독, ADR-0020)

  engine_version = "16.16"
  # PoC 기간 최소 크기 (#565) — 부하 테스트(#372)가 끝나 prod 트래픽이 없다. 부하가 다시 필요하면 이 값만 올린다.
  #   t4g.small(2 vCPU burstable, 2 GiB) 의 max_connections 는 약 200 → KEDA max 까지 늘면 Hikari 합계(최대 620)를 받지 못한다
  # 부하 테스트 때 크기 (#372) — 이벤트 peak 목표 약 15,000 RPS 기준. 2026-12-13 실측:
  #   t4g.medium(2 vCPU burstable) 은 약 6,800 RPS 에서 CPU 70% (baseline 20% 계속 초과),
  #   m7g.2xlarge(8 vCPU) 는 16,000~19,000 RPS 에서 25~32% (약 2~2.6 vCPU) → 15,000 이면 약 2 vCPU
  #   → m7g.xlarge(4 vCPU) 에서 약 50%. m7g.large(2 vCPU) 는 여유가 없다
  instance_class           = "db.t4g.small"
  apply_immediately        = true # [임시] maintenance window 까지 미루지 않고 바로 적용 (failover 1~2분). 적용 확인 뒤 false 로 되돌리는 PR
  multi_az                 = true
  allocated_storage_gb     = 50
  max_allocated_storage_gb = 200
  backup_retention_days    = 7 # PITR. 장기 보관은 아래 AWS Backup (#236)
  deletion_protection      = true
  tags                     = merge(local.tags, { Backup = "daily" }) # AWS Backup 대상 (#236)

  # CloudWatch 알람 → SNS → Slack (#140, #355). 나머지 기준값은 모듈 기본값 (디스크 5GB, CPU 80%, slot WAL 50%)
  alarm_topic_arn = module.alerting.topic_arn
  # 기본 max_connections = LEAST(DBInstanceClassMemory/9531392, 5000). db.t4g.small(2GiB) ≈ 200 → 약 80% (#565).
  #   db.m7g.xlarge(16GiB) 로 올리면 1300 으로 되돌린다. 실제 값은 SHOW max_connections 로 확인 후 조정
  alarm_connections = 160

  # Performance Insights — 1분 평균 CPU 70% 인데 BEGIN 이 1초를 넘긴 순간 대기를 wait event·SQL 별로 보려고 (2026-12-13 부하 테스트 Round 4, #372)
  performance_insights_enabled = true
}

module "redis" {
  source     = "../../../modules/aws/elasticache" # Valkey — 이벤트 판정 + 보상 Stream (ADR-0007, 0019)
  name       = local.name
  vpc_id     = data.terraform_remote_state.network.outputs.vpc_id
  subnet_ids = data.terraform_remote_state.network.outputs.data_subnet_ids

  node_type               = "cache.t4g.small"
  num_cache_clusters      = 2
  multi_az                = true
  snapshot_retention_days = 1
  apply_immediately       = false
  tags                    = local.tags

  # TLS 전환 완료 (#197): 앱·redis-exporter 가 TLS 로 옮긴 뒤(#338) 평문 차단
  transit_encryption_enabled = true
  transit_encryption_mode    = "required"

  # CloudWatch 알람 → SNS → Slack (#415). 메모리 75%·eviction·CPU 45% (노드별)
  alarm_topic_arn = module.alerting.topic_arn
}

# 키 구성은 k8s/platform/external-secrets/README.md
module "app_secrets" {
  source = "../../../modules/aws/app-secrets"
  name   = local.name
  secrets = {
    db-migration      = "db-migration Job - point_migrator DB credentials"
    user-service      = "user-service - user_service DB credentials, JWT private key"
    point-command     = "point-command - point_command DB credentials, JWT public key, Redis endpoint"
    point-query       = "point-query - point_query DB credentials, JWT public key"
    event-service     = "event-service - JWT public key, admin API token, Redis endpoint"
    grafana           = "Grafana admin login (admin-user, admin-password)"
    argocd            = "ArgoCD admin login (admin.password bcrypt hash, admin.passwordMtime)"
    alertmanager      = "Alertmanager Slack incoming webhook URL (slack-webhook-url) - prod only"
    dr-replicator     = "RDS logical replication account dr_replicator (password) - prod only, used by cdc/publication.sql and Cloud SQL subscription"
    dr-cloudsql-admin = "Cloud SQL (DR standby) admin postgres (password) - prod only, read by ops server during dr-failback.yml (ADR-0031)"
    dr-smoke          = "DR smoke test account (email, password) - prod only, read by ops server for the AWS smoke after failback (#553)"
  }
  recovery_window_days = 7
  tags                 = local.tags
}

# Loki 로그 저장 버킷 (ADR-0026). 권한(Pod Identity)·Loki Application 은 30-cluster (modules/aws/observability)
module "loki_storage" {
  source        = "../../../modules/aws/loki-storage"
  name          = local.name
  force_destroy = false # prod: 로그가 남아 있으면 destroy 가 실패한다 (실수로 지우지 않게)
  tags          = local.tags
}

# AWS Backup — prod RDS 장기 보관 (일간 02:00 KST·35일, 월간 매월 1일·1년). dev 는 비용 때문에 제외 (#236)
#   대상 = Backup=daily AND project=point-platform 태그를 가진 RDS DB (공용 계정의 다른 리소스 제외)
module "backup" {
  source         = "../../../modules/aws/backup"
  name           = local.name
  selection_tags = { Backup = "daily", project = local.tags.project }
  tags           = local.tags

  # 백업 작업 실패·중단·만료 → SNS → Slack (#419)
  alert_topic_arn = module.alerting.topic_arn
}

# AWS 알림 SNS 토픽 → Slack (#355). Slack ID 가 없으면 토픽만 만든다 (콘솔에서 워크스페이스 승인 후 Variables 에 넣는다)
#   알람 규칙은 각 이슈에서 module.alerting.topic_arn 을 쓴다 (#140 RDS, #199 Budgets)
module "alerting" {
  source           = "../../../modules/aws/alerting"
  name             = local.name
  slack_team_id    = var.slack_team_id
  slack_channel_id = lookup(var.slack_channel_ids, local.env, "")
  tags             = local.tags
}

# AWS 로그 장기 보관 (goal #457, #458) — Flow Logs·DNS·CloudTrail·ALB·WAF·RDS·EKS 를 S3 에 남기고 Athena 로 조회한다
module "log_archive" {
  source = "../../../modules/aws/log-archive"
  name   = local.name
  # VPC Flow Logs·Resolver 쿼리 로그가 이 버킷에 쓸 수 있게 (#459)
  allow_aws_log_delivery = true
  # 계정 감사 trail(cloudtrail.tf) 이 쓸 수 있게 (#460)
  cloudtrail_trail_name = "point-audit"
  # prod: Object Lock 365일, 30일 뒤 Glacier Instant Retrieval(Athena 조회 가능), 365일 뒤 삭제 — DR 아카이브와 같은 정책
  object_lock_days      = 365
  glacier_ir_after_days = 30
  expiration_days       = 365
  tags                  = local.tags
}

# RDS postgresql 로그 → Firehose → 로그 아카이브 (goal #457, #463). CloudWatch 로그 그룹은 그대로 (Grafana 조회)
module "rds_logs" {
  source          = "../../../modules/aws/log-firehose"
  name            = "${local.name}-rds-logs"
  bucket_arn      = module.log_archive.bucket_arn
  prefix          = "cwlogs/rds/"
  log_group_names = [module.rds.log_group_name]
  tags            = local.tags
}

# ALB 접근 로그 버킷 (goal #457, #461) — 로그 아카이브와 나눈다
#   k8s Gateway(LoadBalancerConfiguration)에 버킷 이름을 적어야 해서 계정 ID 없는 이름을 쓴다 (Public 레포, #100)
#   Object Lock 은 켜지 않는다 — ALB 로그 전달이 Object Lock 버킷을 지원하는지 확인되지 않았다 (#458)
module "alb_logs" {
  source                 = "../../../modules/aws/log-archive"
  name                   = local.name
  bucket_name            = "point-platform-${local.env}-alb-logs" # k8s/overlays/aws-prod 의 access_logs.s3.bucket 과 같아야 한다
  object_lock_days       = null
  glacier_ir_after_days  = 30 # 로그 아카이브와 같은 정책 (Athena 조회 가능 등급)
  expiration_days        = 365
  allow_elb_log_delivery = true
  tags                   = local.tags
}

# AWS 로그 조회 — Athena (goal #457, #465). 워크그룹 point-prod-logs → DB point_prod_logs
#   테이블: vpc_flow_logs · dns_query_logs · alb_access_logs · cwlogs(RDS·WAF·EKS) · cloudtrail. 쿼리 예시는 docs/05-operations/observability.md
module "log_athena" {
  source             = "../../../modules/aws/log-athena"
  name               = local.name
  log_archive_bucket = module.log_archive.bucket_name
  alb_logs_bucket    = module.alb_logs.bucket_name
  vpc_id             = data.terraform_remote_state.network.outputs.vpc_id
  cloudtrail_enabled = true # 계정 감사 trail(cloudtrail.tf) 이 이 버킷에 쓴다 (#460)
  tags               = local.tags
}
