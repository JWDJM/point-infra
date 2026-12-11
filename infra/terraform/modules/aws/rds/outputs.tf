output "endpoint" {
  description = "접속 호스트 (Multi-AZ 장애 조치 시에도 같은 DNS)"
  value       = aws_db_instance.this.address
}

output "port" {
  description = "접속 포트"
  value       = aws_db_instance.this.port
}

output "master_secret_arn" {
  description = "마스터 비밀번호가 든 Secrets Manager 시크릿 ARN (RDS 관리)"
  value       = aws_db_instance.this.master_user_secret[0].secret_arn
}

output "security_group_id" {
  description = "sg-rds"
  value       = aws_security_group.this.id
}

output "identifier" {
  description = "DB 인스턴스 식별자 (CloudWatch 지표 차원 DBInstanceIdentifier)"
  value       = aws_db_instance.this.identifier
}

output "log_group_name" {
  description = "postgresql 로그의 CloudWatch 로그 그룹 이름 (S3 사본은 modules/aws/log-firehose, #463)"
  value       = aws_cloudwatch_log_group.postgresql.name
}
