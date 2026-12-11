# DR 기간 로그 보관 — Cloud Logging sink → GCS 아카이브 (#448)
# DR 중에는 Cloud Logging 에서 보지만 기본 버킷(_Default)은 30일이고, Pilot Light 라 GKE 를 지우면 클러스터 화면도 사라진다.
# → DR 때 볼 로그를 이 버킷에 1시간 단위 JSON 파일로 모아 두고, Failback 뒤 CI 워크플로로 AWS S3 로 옮겨 장기 보관한다 (#448 후속 PR).
# GCP 안에서 끝나므로 DR 경로가 AWS 에 의존하지 않는다 (ADR-0010). 평시에는 GKE 가 없어 Cloud SQL 로그만 조금 쌓인다.

locals {
  # DR 때 볼 로그만: point 앱 컨테이너, DR Cloud SQL(postgres 로그), Cloud NAT 오류(gcp-dr-compute 가 ERRORS_ONLY 로 남김)
  #   LB 요청 로그는 양이 많아 넣지 않는다 (#448 "정할 것")
  dr_obs_archive_filter = join(" OR ", [
    "(resource.type=\"k8s_container\" AND resource.labels.namespace_name=\"point\")",
    "(resource.type=\"cloudsql_database\" AND resource.labels.database_id=\"${local.dr_sql_database_id}\")",
    "resource.type=\"nat_gateway\"",
  ])
}

resource "google_storage_bucket" "dr_obs_archive" {
  #checkov:skip=CKV_GCP_62:접근 로그 불필요 — sink 만 쓰고, 이관 워크플로만 읽는 아카이브 버킷
  #checkov:skip=CKV_GCP_78:버전 관리 불필요 — sink 는 시간별 새 파일만 만들고 덮어쓰지 않는다. 수명 정책으로 지운다
  name                        = "point-platform-dr-obs-archive"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced" # 앱 로그에 사용자 정보가 섞일 수 있다
  labels                      = local.labels

  # 60일 뒤 삭제 — DR 기간 + 사후 분석 + S3 이관 확인에 충분하다. 장기 보관은 AWS S3 가 맡는다 (#448)
  #   저장 등급은 바꾸지 않는다: Nearline 30일·Coldline 90일 최소 보관이라 60일 안에 지우면 조기 삭제 요금만 붙는다
  #   DR 이 길어져 60일 안에 이관하지 못하면 이 값을 늘려 apply 한다 (dr-runbook)
  lifecycle_rule {
    condition {
      age = 60
    }
    action {
      type = "Delete"
    }
  }

  # 보존 잠금(retention_policy is_locked)은 걸지 않는다 — 한 번 걸면 되돌릴 수 없고 기간 동안 버킷·객체를 못 지운다
}

resource "google_logging_project_sink" "dr_obs_archive" {
  #checkov:skip=CKV2_GCP_4:보존 잠금 미적용 — 되돌릴 수 없고 기간 중 삭제 불가. 60일 수명 정책 + S3 이관으로 보관 (#448)
  name                   = "point-dr-obs-archive"
  description            = "DR 기간 로그 보관 — GCS 아카이브 (#448)"
  destination            = "storage.googleapis.com/${google_storage_bucket.dr_obs_archive.name}"
  filter                 = local.dr_obs_archive_filter
  unique_writer_identity = true

  depends_on = [google_project_service.this] # logging.googleapis.com
}

# sink 의 쓰기 서비스 계정은 이 버킷에 새 파일을 만드는 것만
resource "google_storage_bucket_iam_member" "dr_obs_archive_writer" {
  bucket = google_storage_bucket.dr_obs_archive.name
  role   = "roles/storage.objectCreator"
  member = google_logging_project_sink.dr_obs_archive.writer_identity
}

# --- 이관 워크플로 (.github/workflows/dr-archive-export.yml, #448 PR ③) --------------------------
# Failback 뒤 이 버킷을 읽어 AWS S3 아카이브로 옮기는 SA. 이 버킷 읽기만 — 쓰기·삭제 없음 (WIF, 키 없음)
resource "google_service_account" "dr_archive_export" {
  account_id   = "gha-dr-archive-export"
  display_name = "GitHub Actions dr-archive-export (GCP)"
  description  = "point-infra dr-archive-export.yml (environment dr-archive-export 승인) 의 DR 로그 아카이브 읽기 (#448)"

  depends_on = [google_project_service.wif]
}

resource "google_storage_bucket_iam_member" "dr_obs_archive_reader" {
  bucket = google_storage_bucket.dr_obs_archive.name
  role   = "roles/storage.objectViewer" # 객체 목록·읽기만
  member = google_service_account.dr_archive_export.member
}

# environment dr-archive-export 를 지정한 job 만 가장할 수 있다 (environment 설정에서 배포 브랜치를 main 으로 제한)
resource "google_service_account_iam_member" "dr_archive_export_wif" {
  service_account_id = google_service_account.dr_archive_export.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/${local.terraform_subject_prefix}:environment:dr-archive-export"
}
