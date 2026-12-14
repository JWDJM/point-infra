# 점검 안내 페이지 — AWS ALB 가 응답하지 않을 때 Route 53 이 자동으로 보내는 곳 (ADR-0030, #508)
#   GCS 정적 페이지 한 장 + 항상 켜 두는 HTTPS 로드밸런서. 전부 GCP 안이라 AWS 장애와 무관하다 (ADR-0010)
#   GKE Gateway(DR 앱)와는 고정 IP·certmap 을 따로 쓴다 — DR 앱이 없을 때도 떠 있어야 하므로
#   Route 53 연결(global/aws/dns)은 ALB 보안그룹 작업 뒤 마지막에 한다 — 이 파일만으로는 트래픽이 오지 않는다

resource "google_storage_bucket" "maintenance" {
  #checkov:skip=CKV_GCP_114:로드밸런서가 익명으로 읽는 공개 점검 페이지 버킷 — HTML 한 장, 민감 정보 없음
  #checkov:skip=CKV_GCP_62:접근 로그 불필요 — 정적 안내 페이지 하나
  #checkov:skip=CKV_GCP_78:버전 관리 불필요 — 원본은 Git(maintenance/index.html)
  name                        = "point-platform-dr-maintenance"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "inherited"
  force_destroy               = true # 내용은 Git 에서 다시 올린다
  labels                      = local.labels

  # 어떤 경로로 들어와도 안내 페이지를 보여 준다 (/ → index.html, 없는 경로 → index.html, 상태 코드 404)
  website {
    main_page_suffix = "index.html"
    not_found_page   = "index.html"
  }
}

resource "google_storage_bucket_iam_member" "maintenance_public_read" {
  #checkov:skip=CKV_GCP_28:사용자 브라우저가 로드밸런서를 거쳐 익명으로 읽는 공개 안내 페이지
  bucket = google_storage_bucket.maintenance.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"
}

resource "google_storage_bucket_object" "maintenance_index" {
  bucket        = google_storage_bucket.maintenance.name
  name          = "index.html"
  content       = file("${path.module}/maintenance/index.html") # 내용이 바뀌면 새로 올린다
  content_type  = "text/html; charset=utf-8"
  cache_control = "no-store" # 브라우저·중간 캐시가 붙잡으면 복구 뒤 원래 사이트로 늦게 돌아간다
}

resource "google_compute_backend_bucket" "maintenance" {
  name        = "point-dr-maintenance"
  description = "점검 안내 페이지 (ADR-0030)"
  bucket_name = google_storage_bucket.maintenance.name
  enable_cdn  = false # 페이지 한 장, 캐시하면 문구 수정이 늦게 반영된다
}

# 점검 페이지 전용 고정 IP — Route 53 점검 페이지 레코드(Secondary)가 가리킨다. dr-ingress-ip 와 분리
resource "google_compute_global_address" "maintenance" {
  name   = "point-dr-maintenance-ip"
  labels = local.labels
}

# 인증서는 기존 point-dr-cert(DNS 인증, #282)를 재사용하고 certmap 만 따로 만든다
resource "google_certificate_manager_certificate_map" "maintenance" {
  name       = "point-dr-maintenance-certmap"
  labels     = local.labels
  depends_on = [google_project_service.this]
}

resource "google_certificate_manager_certificate_map_entry" "maintenance" {
  name         = "point-dr-maintenance-certmap-entry"
  map          = google_certificate_manager_certificate_map.maintenance.name
  certificates = [google_certificate_manager_certificate.dr.id]
  hostname     = var.dr_domain
  labels       = local.labels
}

resource "google_compute_url_map" "maintenance" {
  name            = "point-dr-maintenance"
  description     = "모든 요청 → 점검 안내 페이지 (ADR-0030)"
  default_service = google_compute_backend_bucket.maintenance.id
}

resource "google_compute_target_https_proxy" "maintenance" {
  name            = "point-dr-maintenance"
  url_map         = google_compute_url_map.maintenance.id
  certificate_map = "//certificatemanager.googleapis.com/${google_certificate_manager_certificate_map.maintenance.id}"
  ssl_policy      = google_compute_ssl_policy.dr.id # TLS 1.2 이상 (#208 과 같은 기준)

  # 브라우저는 같은 주소의 열린 연결을 재사용한다 → 30초마다 새로고침하면 연결이 계속 살아 있어
  #   주소(DNS)가 AWS 로 돌아가도 이 로드밸런서에 붙어 있게 된다. 쉬는 연결을 5초(최소값) 만에 끊어
  #   다음 새로고침 때 주소를 다시 찾게 한다. QUIC 도 같은 이유로 끈다
  http_keep_alive_timeout_sec = 5
  quic_override               = "DISABLE"
}

resource "google_compute_global_forwarding_rule" "maintenance_https" {
  name                  = "point-dr-maintenance-https"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_protocol           = "TCP"
  port_range            = "443"
  ip_address            = google_compute_global_address.maintenance.id
  target                = google_compute_target_https_proxy.maintenance.id
  labels                = local.labels
}

# http:// 로 들어온 요청은 https:// 로 보낸다 (AWS ALB 의 80 → 443 리디렉트와 같은 동작)
resource "google_compute_url_map" "maintenance_http_redirect" {
  name        = "point-dr-maintenance-http-redirect"
  description = "HTTP → HTTPS (ADR-0030)"
  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

resource "google_compute_target_http_proxy" "maintenance_http_redirect" {
  name    = "point-dr-maintenance-http-redirect"
  url_map = google_compute_url_map.maintenance_http_redirect.id
}

resource "google_compute_global_forwarding_rule" "maintenance_http" {
  name                  = "point-dr-maintenance-http"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_protocol           = "TCP"
  port_range            = "80"
  ip_address            = google_compute_global_address.maintenance.id
  target                = google_compute_target_http_proxy.maintenance_http_redirect.id
  labels                = local.labels
}
