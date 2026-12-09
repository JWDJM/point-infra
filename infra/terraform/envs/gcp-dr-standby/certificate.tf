# gcp-dr Gateway HTTPS 인증서 (#282)
#   평시 DNS 는 AWS ALB 를 가리키므로 LB 인증이 아니라 DNS 인증(CNAME)으로 미리 발급해 둔다
#   CNAME 은 global/aws/dns 가 Route 53 에 넣는다 (output dr_cert_dns_auth_record)
resource "google_certificate_manager_dns_authorization" "dr" {
  name       = "point-dr-dns-auth"
  domain     = var.dr_domain
  labels     = local.labels
  depends_on = [google_project_service.this]
}

resource "google_certificate_manager_certificate" "dr" {
  name   = "point-dr-cert"
  labels = local.labels
  managed {
    domains            = [var.dr_domain]
    dns_authorizations = [google_certificate_manager_dns_authorization.dr.id]
  }
}

resource "google_certificate_manager_certificate_map" "dr" {
  name       = "point-dr-certmap" # gcp-dr Gateway 어노테이션 networking.gke.io/certmap 값
  labels     = local.labels
  depends_on = [google_project_service.this]
}

resource "google_certificate_manager_certificate_map_entry" "dr" {
  name         = "point-dr-certmap-entry"
  map          = google_certificate_manager_certificate_map.dr.name
  certificates = [google_certificate_manager_certificate.dr.id]
  hostname     = var.dr_domain
  labels       = local.labels
}

# TLS 1.2 이상 — AWS ALB 정책(#208)과 맞춘다. GCPGatewayPolicy 가 이름으로 참조
resource "google_compute_ssl_policy" "dr" {
  name            = "point-dr-ssl"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
}
