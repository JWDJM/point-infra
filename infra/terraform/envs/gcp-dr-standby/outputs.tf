# gcp-dr-compute 가 참조할 값 (network self_link, subnet, cloudsql private ip, static ip 등)
output "artifact_registry" { value = google_artifact_registry_repository.apps.id }

output "network_name" {
  description = "VPC 이름"
  value       = module.network.network_name
}
output "subnet_name" {
  description = "노드 서브넷 이름"
  value       = module.network.subnet_name
}
output "pods_range_name" {
  description = "GKE ip_allocation_policy.cluster_secondary_range_name 에 넣을 값"
  value       = module.network.pods_range_name
}
output "services_range_name" {
  description = "GKE ip_allocation_policy.services_secondary_range_name 에 넣을 값"
  value       = module.network.services_range_name
}
output "ingress_ip" {
  description = "dr-ingress-ip (Global Static IP)"
  value       = module.network.ingress_ip
}
output "router_name" {
  description = "Cloud Router 이름 (HA VPN BGP 에서 재사용)"
  value       = module.network.router_name
}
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

output "cloudsql_instance_name" {
  description = "Cloud SQL 인스턴스 이름 (승격 스크립트 promote-cloudsql.sh 가 읽는다)"
  value       = module.cloudsql.instance_name
}
output "cloudsql_connection_name" {
  description = "Cloud SQL 커넥션 이름 (<프로젝트>:<리전>:<인스턴스>)"
  value       = module.cloudsql.connection_name
}
output "cloudsql_private_ip" {
  description = "Cloud SQL 사설 IP (PSA 대역 10.30.0.0/20 — 앱 DB URL·cdc/subscription.sql 에 쓴다)"
  value       = module.cloudsql.private_ip
}

output "dr_cert_dns_auth_record" {
  description = "Route 53 에 넣을 DNS 인증 CNAME (global/aws/dns, #282)"
  value       = google_certificate_manager_dns_authorization.dr.dns_resource_record[0]
}

output "gke_node_sa_email" {
  description = "GKE 노드 SA email — gcp-dr-compute 가 노드 풀에 붙인다 (#295)"
  value       = google_service_account.gke_node.email
}

output "gcp_dr_sa_email" {
  description = "dr-failover SA email — point-infra Variable GCP_DR_SA 에 등록 (#295)"
  value       = google_service_account.dr_failover.email
}

output "dr_dns_flag_url" {
  description = "DR DNS 깃발 공개 URL — Route 53 헬스체크 대상, switch-dns.sh 가 내용을 aws/gcp 로 바꾼다 (#279)"
  value       = "https://storage.googleapis.com/${google_storage_bucket.dr_dns_flag.name}/${google_storage_bucket_object.dr_dns_flag.name}"
}

output "dr_obs_archive_bucket" {
  description = "DR 기간 로그 아카이브 GCS 버킷 — Failback 후 이관 워크플로가 읽는다 (#448)"
  value       = google_storage_bucket.dr_obs_archive.name
}

output "dr_archive_export_sa" {
  description = "이관 워크플로 GCP SA 이메일. point-infra 의 GitHub Variable GCP_DR_ARCHIVE_SA 에 넣는다 (#448)"
  value       = google_service_account.dr_archive_export.email
}

output "maintenance_ip" {
  description = "점검 안내 페이지 고정 IP — Route 53 점검 페이지 레코드(ADR-0030)가 가리킨다 (#508)"
  value       = google_compute_global_address.maintenance.address
}
