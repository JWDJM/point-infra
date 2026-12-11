# 상시 유지 리소스 (Pilot Light의 "불씨")
#  - VPC / 서브넷 / Private Service Access
#  - Cloud SQL (논리 복제 구독자 — ADR-0020, prevent_destroy)
#  - Global Static IP (Route 53 Secondary 레코드에 사전 등록)
#  - Artifact Registry (CI 이중 푸시), Secret Manager
#  - GitHub Actions WIF + AR push SA (github-wif.tf)
#  - Cloud Router (HA VPN 은 envs/shared-vpn)

locals {
  apis = [
    "compute.googleapis.com",
    "servicenetworking.googleapis.com",  # Private Service Access
    "sqladmin.googleapis.com",           # Cloud SQL
    "certificatemanager.googleapis.com", # Certificate Manager (#282)
    "container.googleapis.com",          # GKE — gcp-dr-compute 에서 이동 (#295)
    "logging.googleapis.com",            # DR 로그 아카이브 sink (#448)
  ]
  labels = {
    project     = "point-platform"
    env         = "dr-standby"
    managed-by  = "terraform"
    cost-center = "portfolio" # AWS 공통 태그와 같은 값
  }
}

resource "google_project_service" "this" {
  for_each           = toset(local.apis)
  service            = each.value
  disable_on_destroy = false # 팀 공용 프로젝트 → destroy 때 API 를 끄면 팀원 작업이 깨진다
}

# module Network
module "network" {
  source = "../../modules/gcp/network"
  name   = "point-dr"
  region = var.region
  # cidr network-design.md 에서 팀 설계한 대역.
  subnet_cidr   = "10.20.0.0/20"
  pods_cidr     = "10.24.0.0/14"
  services_cidr = "10.28.0.0/20"
  psa_cidr      = "10.30.0.0/20"
  router_asn    = 64514 #network-design.md 에서 팀 설계한 GCP 쪽 ASN. AWS VGW 기본 64512 와 달라야 한다
  labels        = local.labels
  depends_on    = [google_project_service.this] # Private Service Access API
}
# module "cloudsql"
module "cloudsql" {
  source                = "../../modules/gcp/cloudsql"
  name                  = "point-dr-pg"
  region                = var.region
  network_id            = module.network.network_id
  psa_connection        = module.network.psa_connection
  database_version      = "POSTGRES_16"      # RDS 16.x 와 메이저 버전 맞춤 (논리 복제)
  tier                  = "db-custom-1-3840" # 평시 구독 apply 용 최소 사양 - 부하테스트 후 확정예정
  disk_size_gb          = 20
  backup_retention_days = 7
  database_name         = "point"
  deletion_protection   = true
  labels                = local.labels
  depends_on            = [google_project_service.this]
}
# HA VPN 은 envs/shared-vpn 에서 만든다 (#265) — standby 는 VPN 에 의존하지 않는다 (ADR-0010)

resource "google_artifact_registry_repository" "apps" {
  location      = var.region
  repository_id = "point-apps"
  format        = "DOCKER"
  labels        = local.labels

  # 같은 태그 덮어쓰기·이동·삭제 금지 (ECR IMMUTABLE 과 같은 정책). 새 태그 생성은 막지 않는다
  #   point-backend ci.yml 의 이중 push 가 "양쪽 digest 가 같다"는 전제로 동작한다
  # 정리 정책(cleanup_policies)은 두지 않는다: 불변 태그 저장소에서는 태그 붙은 이미지를 정리 정책으로 지울 수 없고,
  #   CI 는 항상 sha- 태그로 push 해서 태그 없는 이미지가 거의 생기지 않는다 → 수동 정리 절차는 security.md
  docker_config {
    immutable_tags = true
  }

  depends_on = [google_project_service.wif] # github-wif.tf
}
