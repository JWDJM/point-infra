# 장애 시에만 apply, 복구 후 destroy.
# 실행 주체: .github/workflows/dr-failover.yml (승인 필요)
#
# 순서: GKE → ArgoCD(helm) → root-gcp-dr App + apps-gcp-dr App(AR 주소 주입, #122) → (Git) db-migration Job + user-service·point-command·point-query + maintenance 자동 배포

# 의도적으로 terraform_remote_state(S3) 를 사용하지 않는다.
# standby 출력값은 GCS state 에서만 읽는다.
data "terraform_remote_state" "standby" {
  backend = "gcs"
  config = {
    bucket = var.gcp_state_bucket
    prefix = "envs/gcp-dr-standby"
  }
}

locals {
  standby = data.terraform_remote_state.standby.outputs

  labels = {
    project     = "point-platform"
    env         = "dr-compute"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }
}
resource "google_compute_router_nat" "this" {
  name                               = "point-dr-nat"
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
  router                             = local.standby.router_name
  region                             = var.region
  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

module "gke" {
  source               = "../../modules/gcp/gke"
  project_id           = var.project_id
  name                 = "point-dr-gke"
  zone                 = "${var.region}-a"
  network              = local.standby.network_name
  subnetwork           = local.standby.subnet_name
  pods_range_name      = local.standby.pods_range_name
  services_range_name  = local.standby.services_range_name
  master_ipv4_cidr     = "10.20.16.0/28"
  node_count           = 3               # 2,000 RPS 조회에 point-query 약 11개(×500m) + 앱·시스템 pod → 2개(할당 약 7.8 core)로는 부족 (2026-12-11 DR 부하 테스트, #489)
  machine_type         = "e2-standard-4" # 4 vCPU / 16GB
  node_service_account = local.standby.gke_node_sa_email

  labels = local.labels

  # NAT가 먼저 생성되어야 노드가 외부 이미지(ArgoCD, ESO 차트)를 받는다
  depends_on = [
    google_compute_router_nat.this,
  ]
}

module "argocd" {
  source       = "../../modules/gcp/argocd-bootstrap"
  git_repo_url = var.git_repo_url
  # AR 주소는 project_id 로 만든다 — overlays/gcp-dr 의 PROJECT_ID 자리표시자를 이 값으로 덮어쓴다 (#122)
  image_registry = "${var.region}-docker.pkg.dev/${var.project_id}/point-apps"
  depends_on     = [module.gke]
}
