# point-infra Terraform CI → GCP 인증 (#147). AWS global/aws/github-oidc 의 gha-terraform-plan·apply 와 같은 구조
#   흐름: GitHub OIDC 토큰 → 공급자 github-terraform(point-infra 만) → sub 로 plan/apply SA 가장 → 단기 access token
#   plan  SA gha-tf-plan-gcp  : PR·main 에서 plan 만 (읽기 + state 락 파일)
#   apply SA gha-tf-apply-gcp : main 머지 후 environment terraform-apply 승인을 거친 job 만
#   AWS 를 참조하지 않는다 (ADR-0010)
#
# 부트스트랩 (AGENTS §4.1 ⑤(1) CI 자격 증명 부트스트랩): 이 파일의 리소스만 관리자가 Cloud Shell 에서 1회 -target apply.
#   그 밖의 변경(예: app-secrets.tf)은 CI 가 apply 한다 — docs/04-infrastructure/terraform-guide.md
#
# apply SA 에는 프로젝트 IAM 관리 권한(projectIamAdmin)을 주지 않는다 — 프로젝트를 같이 쓰므로 CI 가 자기 권한을 넓힐 수 없게.
#   그래서 아래 google_project_iam_member(CI SA 의 프로젝트 역할)를 바꾸는 변경은 CI apply 가 실패한다 → 사람이 ⑤(1) 절차로 한다

locals {
  # GitHub OIDC sub (immutable 형식: repo:<조직>@<조직 ID>/<레포>@<레포 ID>:...) — AWS terraform_*_subjects 와 같은 값
  terraform_subject_prefix = "repo:${var.github_org}@${var.github_org_id}/point-infra@${var.github_repository_ids["point-infra"]}"
  terraform_plan_subjects = [
    "${local.terraform_subject_prefix}:pull_request",
    "${local.terraform_subject_prefix}:ref:refs/heads/main",
  ]
  # environment 를 지정한 job 은 sub 에 브랜치가 없다 → GitHub environment 설정에서 배포 브랜치를 main 으로 제한 (terraform-apply.yml)
  terraform_apply_subjects = ["${local.terraform_subject_prefix}:environment:terraform-apply"]

  # apply SA 의 프로젝트 역할: 이 root 가 관리하는 리소스 종류만. 새 종류(Cloud SQL·VPC 등)를 추가하면 여기에 역할을 더한다(사람 apply)
  terraform_apply_project_roles = toset([
    "roles/viewer",                          # refresh·data source 읽기
    "roles/iam.securityReviewer",            # IAM 정책 읽기 — viewer 에는 버킷 IAM(storage.buckets.getIamPolicy) 조회가 없다 (#147)
    "roles/serviceusage.serviceUsageAdmin",  # google_project_service
    "roles/iam.workloadIdentityPoolAdmin",   # WIF 풀·공급자
    "roles/iam.serviceAccountAdmin",         # SA 와 SA IAM 바인딩
    "roles/artifactregistry.admin",          # point-apps 저장소와 저장소 IAM
    "roles/secretmanager.admin",             # point-dr-<서비스> 칸과 칸 IAM (#142)
    "roles/compute.networkAdmin",            # VPC·서브넷·Router·주소(PSA·dr-ingress-ip)·피어링 경로, 이후 HA VPN (#172)
    "roles/compute.securityAdmin",           # 방화벽 allow_internal (#172), 이후 Cloud Armor (#230)
    "roles/servicenetworking.networksAdmin", # PSA 연결 google_service_networking_connection (#172)
    "roles/cloudsql.admin",                  # Cloud SQL point-dr-pg (#174)
    "roles/certificatemanager.editor",       # gcp-dr HTTPS 인증서·인증서 맵 (#282)
    "roles/monitoring.dashboardEditor",      # DR 평시 상황판 대시보드 생성 (#303)
    "roles/storage.admin",                   # DR DNS 깃발 버킷·버킷 IAM (dns-flag.tf, #279), DR 로그 아카이브 버킷 (#448)
    "roles/logging.configWriter",            # DR 로그 아카이브 sink (dr-obs-archive.tf, #448)
    # DR 판정 알림 (alerts.tf, #303): 알림 정책 · 이메일 채널 · 외부 접속 확인(Uptime Check)
    "roles/monitoring.alertPolicyEditor",
    "roles/monitoring.notificationChannelEditor",
    "roles/monitoring.uptimeCheckConfigEditor",
  ])

  # dr-failover.yml (environment dr-production 승인 job) 만 DR SA 를 가장한다 (#295)
  dr_failover_subjects = ["${local.terraform_subject_prefix}:environment:dr-production"]

  # DR SA 의 프로젝트 역할: gcp-dr-compute apply + DR 스크립트에 필요한 것만. 프로젝트 IAM 관리 권한은 주지 않는다
  #   (노드 SA·바인딩은 gke-node.tf 가 평시에 만든다)
  dr_failover_project_roles = toset([
    "roles/container.admin",      # GKE 생성·삭제 + 클러스터 안 helm(ArgoCD)·kubectl Job (RBAC 생성 포함)
    "roles/compute.networkAdmin", # Cloud NAT (standby Router 에 추가)
    "roles/cloudsql.admin",       # promote-cloudsql.sh 클론·승격 (#279) — cloudsql.editor 로 되는지는 공식 문서 확인 필요
    "roles/browser",              # data "google_project"(gke 모듈) 읽기. 기본 역할 viewer 는 쓰지 않는다 (CKV_GCP_117) — 나머지 읽기는 위 역할에 포함
  ])
}

# point-infra 전용 공급자. 기존 github-oidc(backend·frontend main 만)와 조건이 달라 따로 둔다
resource "google_iam_workload_identity_pool_provider" "terraform" {
  #checkov:skip=CKV_GCP_125:attribute_condition 이 조직 ID + point-infra 저장소 ID 로 제한한다. Checkov 는 assertion.repository 문자열 비교만 인식
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-terraform"
  display_name                       = "GitHub OIDC (Terraform)"
  description                        = "point-infra terraform-plan·apply (PR·main·environment terraform-apply)"

  attribute_mapping = {
    "google.subject"                = "assertion.sub" # 127바이트 이하 — 위 sub 는 약 80자
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
  }

  # 숫자 ID 로 비교 (이름 재사용 방지 — github-wif.tf 와 같은 이유). ref 는 SA 가장 조건(sub)에서 나눈다
  attribute_condition = join(" && ", [
    "assertion.repository_owner_id == '${var.github_org_id}'",
    "assertion.repository_id == '${var.github_repository_ids["point-infra"]}'",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

# --- plan ---------------------------------------------------------------------------------------
resource "google_service_account" "terraform_plan" {
  account_id   = "gha-tf-plan-gcp"
  display_name = "GitHub Actions terraform plan (GCP)"
  description  = "point-infra PR·main 의 terraform plan — 읽기 + state 락 파일 (WIF, 키 없음)"

  depends_on = [google_project_service.wif]
}

# 읽기 전용 (AWS 의 ReadOnlyAccess 에 해당). 프로젝트를 같이 쓰므로 다른 리소스도 읽을 수 있다 — 쓰기는 없음
resource "google_project_iam_member" "terraform_plan_viewer" {
  project = var.project_id
  role    = "roles/viewer"
  member  = google_service_account.terraform_plan.member
}

# IAM 정책 읽기 전용 — refresh 가 state 버킷·SA·Secret Manager 등의 IAM 멤버를 읽는다.
#   roles/viewer 에는 storage.buckets.getIamPolicy 가 없어 첫 CI plan 이 403 으로 실패했다 (#147, 2026-12-02 KST)
resource "google_project_iam_member" "terraform_plan_security_reviewer" {
  project = var.project_id
  role    = "roles/iam.securityReviewer"
  member  = google_service_account.terraform_plan.member
}

resource "google_storage_bucket_iam_member" "terraform_plan_state_read" {
  bucket = var.gcp_state_bucket
  role   = "roles/storage.objectViewer"
  member = google_service_account.terraform_plan.member
}

# plan 도 GCS backend 락 파일(<prefix>/default.tflock)을 만들고 지운다 → 락 파일에만 쓰기 (state 는 못 바꾼다)
resource "google_storage_bucket_iam_member" "terraform_plan_state_lock" {
  bucket = var.gcp_state_bucket
  role   = "roles/storage.objectUser"
  member = google_service_account.terraform_plan.member

  condition {
    title       = "tflock-only"
    description = "Terraform state 락 파일만"
    expression  = "resource.name.endsWith('.tflock')"
  }
}

resource "google_service_account_iam_member" "terraform_plan_wif" {
  for_each = toset(local.terraform_plan_subjects)

  service_account_id = google_service_account.terraform_plan.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${each.value}"
}

# --- apply --------------------------------------------------------------------------------------
resource "google_service_account" "terraform_apply" {
  account_id   = "gha-tf-apply-gcp"
  display_name = "GitHub Actions terraform apply (GCP)"
  description  = "point-infra main + environment terraform-apply 의 gcp-dr-standby apply (WIF, 키 없음)"

  depends_on = [google_project_service.wif]
}

resource "google_project_iam_member" "terraform_apply" {
  #checkov:skip=CKV_GCP_49:Terraform apply SA — DR 리소스용 서비스 계정을 만들어야 한다. environment 승인으로만 쓴다 (#107)
  for_each = local.terraform_apply_project_roles

  project = var.project_id
  role    = each.value
  member  = google_service_account.terraform_apply.member
}

resource "google_storage_bucket_iam_member" "terraform_apply_state" {
  bucket = var.gcp_state_bucket
  role   = "roles/storage.objectAdmin"
  member = google_service_account.terraform_apply.member
}

resource "google_service_account_iam_member" "terraform_apply_wif" {
  for_each = toset(local.terraform_apply_subjects)

  service_account_id = google_service_account.terraform_apply.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${each.value}"
}

# --- dr-failover ----------------------------------------------------------------------------------
# dr-failover.yml 이 gcp-dr-compute 를 apply 할 때 쓰는 SA (vars.GCP_DR_SA, #295)
resource "google_service_account" "dr_failover" {
  account_id   = "gha-dr-failover-gcp"
  display_name = "GitHub Actions dr-failover (GCP)"
  description  = "point-infra dr-failover.yml (environment dr-production 승인) 의 gcp-dr-compute apply·DR 스크립트 (WIF, 키 없음)"

  depends_on = [google_project_service.wif]
}

resource "google_project_iam_member" "dr_failover" {
  #checkov:skip=CKV_GCP_49:DR failover SA — GKE·NAT·Cloud SQL 승격용. environment dr-production 승인으로만 쓴다 (#295)
  for_each = local.dr_failover_project_roles

  project = var.project_id
  role    = each.value
  member  = google_service_account.dr_failover.member
}

# 노드 풀에 노드 SA 를 붙이려면 그 SA 에 대한 serviceAccountUser 가 필요하다 — 프로젝트 전체가 아니라 노드 SA 에만
resource "google_service_account_iam_member" "dr_failover_node_sa_user" {
  service_account_id = google_service_account.gke_node.name
  role               = "roles/iam.serviceAccountUser"
  member             = google_service_account.dr_failover.member
}

# standby state 읽기 (gcp-dr-compute 의 terraform_remote_state)
resource "google_storage_bucket_iam_member" "dr_failover_state_read" {
  bucket = var.gcp_state_bucket
  role   = "roles/storage.objectViewer"
  member = google_service_account.dr_failover.member
}

# gcp-dr-compute state(·락 파일)에만 쓰기 — standby state 는 못 바꾼다
resource "google_storage_bucket_iam_member" "dr_failover_state_write" {
  bucket = var.gcp_state_bucket
  role   = "roles/storage.objectAdmin"
  member = google_service_account.dr_failover.member

  condition {
    title       = "gcp-dr-compute-state-only"
    description = "envs/gcp-dr-compute/ 접두어만"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${var.gcp_state_bucket}/objects/envs/gcp-dr-compute/\")"
  }
}

resource "google_service_account_iam_member" "dr_failover_wif" {
  for_each = toset(local.dr_failover_subjects)

  service_account_id = google_service_account.dr_failover.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${each.value}"
}
