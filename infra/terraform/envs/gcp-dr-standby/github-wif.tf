# GitHub Actions → GCP 인증 (Workload Identity Federation, ADR-0010)
#   AWS 의 global/aws/github-oidc 와 같은 역할. 서비스 계정 키(JSON)를 만들지 않는다
#   흐름: GitHub OIDC 토큰 → STS 가 아래 공급자 조건으로 검증 → gha-ar-push SA 를 가장(impersonate) → 단기 access token
#   AWS 를 참조하지 않는다 (envs/gcp-dr-*, ADR-0010)

locals {
  # AR 에 push 할 수 있는 레포 (main 브랜치만)
  ar_push_github_repositories = ["point-backend", "point-frontend"]
  ar_push_repository_ids      = sort([for r in local.ar_push_github_repositories : var.github_repository_ids[r]])
}

# WIF·SA 가장·AR 에 필요한 API. 프로젝트를 같이 쓰므로 destroy 해도 API 는 끄지 않는다
resource "google_project_service" "wif" {
  for_each = toset([
    "iam.googleapis.com",
    "iamcredentials.googleapis.com", # SA 가장(generateAccessToken)
    "sts.googleapis.com",            # OIDC 토큰 → 연동 토큰 교환
    "artifactregistry.googleapis.com",
  ])
  service            = each.value
  disable_on_destroy = false
}

# 풀: 외부 ID 를 묶는 단위. 프로젝트에 이미 있는 OpsNow 용 풀, GKE 자동 풀(<프로젝트>.svc.id.goog)과는 별개
# 주의: 풀·공급자를 지워도 30일간 soft delete 상태라 같은 ID 로 바로 다시 만들 수 없다
resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github-actions"
  display_name              = "GitHub Actions"
  description               = "JWDJM GitHub Actions (point-backend·point-frontend main → AR push)"

  depends_on = [google_project_service.wif]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  #checkov:skip=CKV_GCP_125:attribute_condition 이 조직 ID + 저장소 ID 로 제한한다 (이름보다 강함 — 이름 재사용 공격 방지). Checkov 는 assertion.repository 문자열 비교만 인식
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-oidc"
  display_name                       = "GitHub OIDC"

  # 토큰 클레임 → GCP 속성. 감사 로그(principal)에 sub 가 남는다 (google.subject 는 127바이트 이하여야 함)
  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository"          = "assertion.repository"
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.ref"                 = "assertion.ref"
  }

  # 이 조건을 통과한 토큰만 교환된다. GitHub 공급자는 조건이 없으면 다른 조직의 토큰도 들어올 수 있다
  #   이름(JWDJM/point-backend) 대신 숫자 ID 로 비교: 레포를 지우고 같은 이름으로 다시 만들어도(이름 재사용) 통과하지 못한다
  #   2026-07 이후 레포의 immutable sub(repo:<조직>@<ID>/<레포>@<ID>:...)도 같은 ID 를 담고 있으므로 sub 문자열 형식에 의존하지 않는다
  attribute_condition = join(" && ", [
    "assertion.repository_owner_id == '${var.github_org_id}'",
    "assertion.repository_id in [${join(", ", [for id in local.ar_push_repository_ids : "'${id}'"])}]",
    "assertion.ref == 'refs/heads/main'",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
    # allowed_audiences 를 비우면 공급자 전체 리소스 이름이 aud 로 허용된다 (google-github-actions/auth 기본값)
  }
}

# AR push 전용 SA. 키는 만들지 않는다 (WIF 로 가장만)
resource "google_service_account" "ar_push" {
  account_id   = "gha-ar-push"
  display_name = "GitHub Actions AR push"
  description  = "point-backend·point-frontend main CI 가 point-apps 저장소에 이미지 push (WIF)"

  depends_on = [google_project_service.wif]
}

# 권한: point-apps 저장소 하나에만 writer (프로젝트 수준 부여 없음)
#   writer 에 reader 권한이 포함돼 ci.yml 의 digest 비교·레지스트리 간 복사도 된다. 태그 삭제는 repoAdmin 이라 없음
resource "google_artifact_registry_repository_iam_member" "ar_push_writer" {
  location   = google_artifact_registry_repository.apps.location
  repository = google_artifact_registry_repository.apps.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.ar_push.member
}

# 누가 이 SA 를 가장할 수 있는가: 위 풀에서 온 토큰 중 지정 레포 ID 만 (공급자 조건과 이중 확인)
resource "google_service_account_iam_member" "ar_push_wif" {
  for_each = toset(local.ar_push_repository_ids)

  service_account_id = google_service_account.ar_push.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository_id/${each.value}"
}
