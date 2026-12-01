output "loki_role_arn" {
  description = "Loki Pod Identity 역할 ARN (monitoring/loki)"
  value       = aws_iam_role.loki.arn
}

output "grafana_role_arn" {
  description = "Grafana Pod Identity 역할 ARN (monitoring/grafana, CloudWatch 읽기)"
  value       = aws_iam_role.grafana.arn
}

output "loki_application_name" {
  description = "Loki Application 이름 (kubectl -n argocd get application <이름>)"
  value       = local.loki_app_name
}
