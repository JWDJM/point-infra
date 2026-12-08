# RDS for PostgreSQL 16 Multi-AZ — AWS Main DB (ADR-0013, ADR-0006 대체)
# DR 은 PostgreSQL 네이티브 논리 복제: 이 인스턴스가 PUBLICATION, Cloud SQL 이 SUBSCRIPTION 으로 접속해 받는다 (ADR-0020, cdc/)
# 복제 계정·Publication·pg_cron heartbeat 는 cdc/publication.sql, 서비스 계정은 scripts/db/app-roles.sql 로 만든다

resource "aws_db_parameter_group" "this" {
  name   = "${var.name}-pg16"
  family = "postgres16"

  # 논리 복제 (Cloud SQL 구독) — 재부팅 후 적용 (ADR-0013, 0020)
  parameter {
    name         = "rds.logical_replication"
    value        = "1"
    apply_method = "pending-reboot"
  }
  # TLS 강제 (ADR-0013). PG16 은 기본값이 이미 1 이지만 의도를 코드에 남긴다 (기본값이 바뀌어도 강제 유지)
  # apply_method: 기본값과 같은 값은 AWS 가 system 파라미터로 보고 pending-reboot 로 돌려준다 →
  #   provider 기본값(immediate)이면 plan 마다 차이가 난다 (#248). 값이 같아 재부팅은 일어나지 않는다
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }
  # pg_cron: 1초마다 public.dr_heartbeat 갱신 → Cloud SQL 에서 복제 지연(RPO) 측정 (ADR-0020, cdc/publication.sql)
  parameter {
    name         = "shared_preload_libraries"
    value        = "pg_cron"
    apply_method = "pending-reboot"
  }
  # 구독자가 끊기면 slot 이 WAL 을 붙잡는다 → 상한을 두어 스토리지가 차지 않게 (넘으면 slot 무효화 → 구독 재생성, ADR-0020)
  parameter {
    name  = "max_slot_wal_keep_size"
    value = tostring(var.max_slot_wal_keep_size_mb)
  }
  # 느린 쿼리·락 대기를 postgresql 로그에 남긴다 → CloudWatch Logs 로 내보내 Grafana 에서 조회 (#194, #140). 모두 dynamic — 재부팅 없음
  # log_statement = all 은 쓰지 않는다 (모든 쿼리 기록 → 개인정보가 로그에 남을 수 있음)
  parameter {
    name  = "log_min_duration_statement"
    value = tostring(var.log_min_duration_statement_ms)
  }
  # deadlock_timeout(기본 1초)보다 오래 락을 기다리면 기록
  parameter {
    name  = "log_lock_waits"
    value = "1"
  }
  # 느린 쿼리 로그에 바인드 파라미터 값(이메일 등)을 남기지 않는다 — 쿼리 모양만 기록
  parameter {
    name  = "log_parameter_max_length"
    value = "0"
  }

  tags = var.tags
}

resource "aws_kms_key" "this" {
  description         = "${var.name} rds encryption"
  enable_key_rotation = true
  tags                = var.tags
}

resource "aws_db_instance" "this" {
  #checkov:skip=CKV_AWS_157:dev 만 single-AZ (ADR-0028). prod 는 envs/aws-prod/20-data 에서 multi_az = true
  #checkov:skip=CKV_AWS_293:dev 만 삭제 보호 끔 (ADR-0028). prod 는 deletion_protection = true
  identifier     = "${var.name}-pg"
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class
  multi_az       = var.multi_az

  db_name                     = "point"
  username                    = "postgres"
  manage_master_user_password = true # Secrets Manager 자동 관리 (비밀번호를 state·코드에 두지 않음)

  allocated_storage     = var.allocated_storage_gb
  max_allocated_storage = var.max_allocated_storage_gb
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.this.arn

  db_subnet_group_name   = var.db_subnet_group
  vpc_security_group_ids = [aws_security_group.this.id]
  parameter_group_name   = aws_db_parameter_group.this.name
  publicly_accessible    = false

  backup_retention_period   = var.backup_retention_days
  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = !var.deletion_protection
  final_snapshot_identifier = var.deletion_protection ? "${var.name}-pg-final" : null
  copy_tags_to_snapshot     = true

  auto_minor_version_upgrade = true
  apply_immediately          = false # 파라미터·클래스 변경은 유지 관리 기간에

  # postgresql 로그(에러·느린 쿼리·락 대기)를 CloudWatch Logs 로. 로그 그룹은 아래에서 먼저 만든다 (보관 기간 지정)
  enabled_cloudwatch_logs_exports = ["postgresql"]
  depends_on                      = [aws_cloudwatch_log_group.postgresql]

  tags = var.tags
}

# RDS 가 직접 만들면 보관 기간이 무기한 → 먼저 만들어 보관 기간을 정하고, destroy 때 같이 지운다
resource "aws_cloudwatch_log_group" "postgresql" {
  name              = "/aws/rds/instance/${var.name}-pg/postgresql"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# sg-rds (network-design §4): EKS 노드 + GCP Cloud SQL 대역(논리 복제 구독, HA VPN 경유) 5432 만
resource "aws_security_group" "this" {
  name        = "${var.name}-rds"
  description = "RDS PostgreSQL 5432 - EKS nodes, GCP Cloud SQL subscription (ADR-0020)"
  vpc_id      = var.vpc_id
  tags        = var.tags
}

resource "aws_vpc_security_group_ingress_rule" "from_sg" {
  for_each                     = toset(var.allowed_security_group_ids)
  security_group_id            = aws_security_group.this.id
  referenced_security_group_id = each.value
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "PostgreSQL from EKS nodes"
}

resource "aws_vpc_security_group_ingress_rule" "from_cidr" {
  for_each          = toset(var.replication_source_cidrs)
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  description       = "PostgreSQL logical replication subscriber (GCP Cloud SQL via HA VPN)"
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "outbound"
}
