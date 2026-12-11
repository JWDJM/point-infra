output "experiment_template_id" {
  description = "FIS 실험 템플릿 ID — aws fis start-experiment --experiment-template-id <이 값> (사람만, AGENTS §4.1)"
  value       = aws_fis_experiment_template.region_outage.id
}

output "role_arn" {
  description = "FIS 실험 역할 ARN"
  value       = aws_iam_role.this.arn
}
