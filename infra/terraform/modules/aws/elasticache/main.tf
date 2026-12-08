# ElastiCache for Valkey (Redis 프로토콜 호환) — 이벤트 판정(ADR-0007) + 원장 반영 보상 Stream(ADR-0019)
# replication group: Multi-AZ 로 갈 때 리소스를 다시 만들지 않고 노드 수·multi_az 만 바꾼다 (primary endpoint 유지)
# sg-redis 는 인바운드 규칙 없이 만든다 → 접속하는 쪽(envs/aws-<env>/30-cluster)이 "노드 SG → 6379" 를 추가

resource "aws_security_group" "this" {
  name_prefix = "${var.name}-redis-"
  description = "Redis 6379 - inbound rules are added by the cluster layer"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-redis" })

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_elasticache_subnet_group" "this" {
  name       = "${var.name}-redis"
  subnet_ids = var.subnet_ids # Private-Data
  tags       = var.tags
}

resource "aws_elasticache_replication_group" "this" {
  #checkov:skip=CKV2_AWS_50:dev 만 노드 1개·failover 없음 (ADR-0028). prod 는 노드 2개 + multi_az
  replication_group_id = "${var.name}-redis"
  description          = "point Redis (event judging + reward stream)"

  engine               = "valkey"
  engine_version       = var.engine_version
  node_type            = var.node_type
  port                 = 6379
  parameter_group_name = var.parameter_group_name

  num_cache_clusters         = var.num_cache_clusters
  automatic_failover_enabled = var.multi_az # 노드 1개면 false 여야 한다
  multi_az_enabled           = var.multi_az

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.this.id]

  at_rest_encryption_enabled = true
  # 전송 암호화(TLS, #197): 무중단 전환 순서 — ① enabled + mode preferred(평문·TLS 둘 다) apply
  #   ② 앱 REDIS_SSL_ENABLED=true·redis-exporter rediss:// (ArgoCD) ③ mode required apply (평문 차단)
  #   Valkey 7.2+ 는 교체 없이 바뀐다 (provider 문서: engine_version < 7.0.5 일 때만 replacement)
  transit_encryption_enabled = var.transit_encryption_enabled
  transit_encryption_mode    = var.transit_encryption_enabled ? var.transit_encryption_mode : null

  snapshot_retention_limit = var.snapshot_retention_days
  apply_immediately        = var.apply_immediately

  tags = merge(var.tags, { Name = "${var.name}-redis" })
}
