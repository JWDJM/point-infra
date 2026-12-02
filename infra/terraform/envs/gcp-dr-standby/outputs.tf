# gcp-dr-compute 가 참조할 값 (network self_link, subnet, cloudsql private ip, static ip 등)
output "artifact_registry" { value = google_artifact_registry_repository.apps.id }

output "gcp_wif_provider" {
  description = "WIF 공급자 전체 이름. point-backend·point-frontend 의 GitHub Variable GCP_WIF_PROVIDER 에 넣는다"
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "gcp_ar_sa" {
  description = "AR push 서비스 계정 이메일. point-backend·point-frontend 의 GitHub Variable GCP_AR_SA 에 넣는다"
  value       = google_service_account.ar_push.email
}

output "gcp_tf_wif_provider" {
  description = "Terraform CI 용 WIF 공급자 전체 이름. point-infra 의 GitHub Variable GCP_TF_WIF_PROVIDER 에 넣는다 (#147)"
  value       = google_iam_workload_identity_pool_provider.terraform.name
}

output "gcp_tf_plan_sa" {
  description = "terraform plan SA 이메일. point-infra 의 GitHub Variable GCP_TF_PLAN_SA 에 넣는다"
  value       = google_service_account.terraform_plan.email
}

output "gcp_tf_apply_sa" {
  description = "terraform apply SA 이메일. point-infra 의 GitHub Variable GCP_TF_APPLY_SA 에 넣는다"
  value       = google_service_account.terraform_apply.email
}
