output "repository_urls" {
  description = "리포지토리 이름 => URL (docker push 대상)"
  value       = { for k, r in aws_ecr_repository.this : k => r.repository_url }
}
