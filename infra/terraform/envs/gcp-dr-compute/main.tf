# 장애 시에만 apply, 복구 후 destroy.
# 실행 주체: .github/workflows/dr-failover.yml (승인 필요)
#
# 순서: GKE → ArgoCD(helm) → root-gcp-dr App + apps-gcp-dr App(AR 주소 주입, #122) → (Git) db-migration Job + user-service·point-command·point-query + maintenance 자동 배포

# 의도적으로 terraform_remote_state(S3) 를 사용하지 않는다.
# standby 출력값은 GCS state 에서만 읽는다.
data "terraform_remote_state" "standby" {
  backend = "gcs"
  config = {
    bucket = "point-platform-tfstate-dr-CHANGE_ME"
    prefix = "envs/gcp-dr-standby"
  }
}

# TODO: module "gke" { source = "../../modules/gcp/gke" ... }

# TODO: module "argocd" {
#   source         = "../../modules/gcp/argocd-bootstrap"
#   git_repo_url   = var.git_repo_url
#   # AR 주소는 project_id 로 만든다 — overlays/gcp-dr 의 PROJECT_ID 자리표시자를 이 값으로 덮어쓴다 (#122)
#   image_registry = "${var.region}-docker.pkg.dev/${var.project_id}/point-apps"
#   depends_on     = [module.gke]
# }
