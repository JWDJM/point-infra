# dev: 개발·검증 — 비용 최소, 30-cluster 는 작업 후 destroy 가능
# SG 는 인바운드 규칙 없이 만든다 → 30-cluster 가 "노드 SG → 5432 / 6379" 를 추가 (30 을 지우면 DB 가 다시 닫힌다)
module "rds" {
  source                     = "../../../modules/aws/rds" # RDS for PostgreSQL 16 (ADR-0013)
  name                       = local.name
  vpc_id                     = data.terraform_remote_state.network.outputs.vpc_id
  db_subnet_group            = data.terraform_remote_state.network.outputs.database_subnet_group
  allowed_security_group_ids = [] # 30-cluster 가 노드 SG 규칙을 추가
  # replication_source_cidrs 기본값 = GCP Cloud SQL 대역 10.30.0.0/20 (논리 복제 구독, ADR-0020)

  engine_version           = "16.16"
  instance_class           = "db.t4g.micro"
  multi_az                 = false
  allocated_storage_gb     = 20
  max_allocated_storage_gb = 100
  backup_retention_days    = 1
  deletion_protection      = false
  tags                     = local.tags
}

module "redis" {
  source     = "../../../modules/aws/elasticache" # Valkey — 이벤트 판정 + 보상 Stream (ADR-0007, 0019)
  name       = local.name
  vpc_id     = data.terraform_remote_state.network.outputs.vpc_id
  subnet_ids = data.terraform_remote_state.network.outputs.data_subnet_ids

  node_type               = "cache.t4g.micro"
  num_cache_clusters      = 1
  multi_az                = false
  snapshot_retention_days = 0
  apply_immediately       = true
  tags                    = local.tags

  # TLS 전환 완료 (#197): 앱·redis-exporter 가 TLS 로 옮긴 뒤(#334) 평문 차단
  transit_encryption_enabled = true
  transit_encryption_mode    = "required"
}

# 키 구성은 k8s/platform/external-secrets/README.md
module "app_secrets" {
  source = "../../../modules/aws/app-secrets"
  name   = local.name
  secrets = {
    db-migration  = "db-migration Job - point_migrator DB credentials"
    user-service  = "user-service - user_service DB credentials, JWT private key"
    point-command = "point-command - point_command DB credentials, JWT public key, Redis endpoint"
    point-query   = "point-query - point_query DB credentials, JWT public key"
    event-service = "event-service - JWT public key, admin API token, Redis endpoint"
    grafana       = "Grafana admin login (admin-user, admin-password)"
    argocd        = "ArgoCD admin login (admin.password bcrypt hash, admin.passwordMtime)"
  }
  recovery_window_days = 0
  tags                 = local.tags
}

# Loki 로그 저장 버킷 (ADR-0026). 권한(Pod Identity)·Loki Application 은 30-cluster (modules/aws/observability)
module "loki_storage" {
  source        = "../../../modules/aws/loki-storage"
  name          = local.name
  force_destroy = true # dev: destroy 때 로그까지 지운다 (재생성 편의)
  tags          = local.tags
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
  # dev: Object Lock 1일 — 서비스별 로그 전달이 Object Lock 버킷에서 되는지 시험하는 곳 (#458). 30일 뒤 삭제
  object_lock_days = 1
  expiration_days  = 30
  tags             = local.tags
}

# RDS postgresql 로그 → Firehose → 로그 아카이브 (goal #457, #463). CloudWatch 로그 그룹은 그대로 (Grafana 조회)
#   Firehose → Object Lock 버킷 전달을 dev 에서 먼저 확인했다 (2026-12-11 KST, 객체에 GOVERNANCE 잠금 적용)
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
  bucket_name            = "point-platform-${local.env}-alb-logs" # k8s/overlays/aws-dev 의 access_logs.s3.bucket 과 같아야 한다
  object_lock_days       = null
  expiration_days        = 30 # dev: 30일 뒤 삭제
  allow_elb_log_delivery = true
  tags                   = local.tags
}

# AWS 로그 조회 — Athena (goal #457, #465). 워크그룹 point-dev-logs → DB point_dev_logs
#   테이블: vpc_flow_logs · dns_query_logs · alb_access_logs · cwlogs(RDS·WAF·EKS). 쿼리 예시는 docs/05-operations/observability.md
module "log_athena" {
  source             = "../../../modules/aws/log-athena"
  name               = local.name
  log_archive_bucket = module.log_archive.bucket_name
  alb_logs_bucket    = module.alb_logs.bucket_name
  vpc_id             = data.terraform_remote_state.network.outputs.vpc_id
  cloudtrail_enabled = false # 계정 감사 trail 은 prod 에만 (#460)
  tags               = local.tags
}
