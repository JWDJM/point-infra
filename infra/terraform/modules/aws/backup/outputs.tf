output "vault_name" {
  description = "백업 vault 이름 (복구 지점 조회: aws backup list-recovery-points-by-backup-vault)"
  value       = aws_backup_vault.this.name
}

output "plan_id" {
  description = "백업 플랜 ID"
  value       = aws_backup_plan.this.id
}
