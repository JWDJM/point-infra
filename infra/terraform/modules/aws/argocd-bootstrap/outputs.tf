output "argocd_namespace" {
  description = "ArgoCD 가 설치된 네임스페이스"
  value       = helm_release.argocd.namespace
}

output "root_application_name" {
  description = "root Application 이름 (kubectl -n argocd get application <이름>)"
  value       = local.root_app_name
}

output "apps_application_name" {
  description = "앱 Application 이름 (kubectl -n argocd get application <이름>)"
  value       = local.apps_app_name
}
