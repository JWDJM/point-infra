output "primary_endpoint" {
  description = "primary 주소 (REDIS_HOST)"
  value       = aws_elasticache_replication_group.this.primary_endpoint_address
}

output "port" {
  description = "포트 (REDIS_PORT)"
  value       = aws_elasticache_replication_group.this.port
}

output "security_group_id" {
  description = "sg-redis (cluster 계층이 6379 규칙 추가)"
  value       = aws_security_group.this.id
}
