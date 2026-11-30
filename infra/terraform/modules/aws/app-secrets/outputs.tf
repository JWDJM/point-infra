output "arns" {
  description = "비밀 칸 ARN (키 => ARN). External Secrets IAM 정책에 정확한 ARN 으로 넣는다"
  value       = { for k, s in aws_secretsmanager_secret.this : k => s.arn }
}

output "names" {
  description = "비밀 칸 이름 (키 => point-<env>/<서비스>). ExternalSecret remoteRef.key"
  value       = { for k, s in aws_secretsmanager_secret.this : k => s.name }
}
