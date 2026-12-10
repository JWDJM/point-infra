# DR DNS 전환 깃발 — ADR-0016 ① (#279)
# Route 53 Primary(alliwant.store → AWS ALB)의 헬스체크가 이 객체를 HTTPS 로 읽어 "aws" 가 있으면 정상으로 본다.
# Failover 때 scripts/dr/switch-dns.sh 가 gcloud 로 내용을 "gcp" 로 바꾼다 → Primary 비정상 → Secondary(dr-ingress-ip) 응답.
# 전환에 AWS API 를 부르지 않으므로 AWS 컨트롤 플레인 장애에도 전환할 수 있다 (ADR-0010).
# ⚠️ 이 버킷·객체가 없어지면 헬스체크가 실패해 prod 가 DR 로 넘어간다 (global/aws/dns 의 dr_dns_failover_enabled = true 일 때)

resource "google_storage_bucket" "dr_dns_flag" {
  #checkov:skip=CKV_GCP_114:Route 53 헬스체커가 익명으로 읽어야 하는 공개 깃발 버킷 — 내용은 "aws"/"gcp" 한 단어
  #checkov:skip=CKV_GCP_62:접근 로그 불필요 — 깃발 객체 하나, 바뀐 이력은 객체 버전으로 남긴다
  name                        = "point-platform-dr-dns-flag"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "inherited"
  labels                      = local.labels

  versioning { enabled = true } # 언제 aws↔gcp 로 바뀌었는지 기록

  lifecycle { prevent_destroy = true }
}

# Route 53 헬스체커는 익명으로 읽는다
resource "google_storage_bucket_iam_member" "dr_dns_flag_public_read" {
  #checkov:skip=CKV_GCP_28:Route 53 헬스체커(익명)가 읽어야 한다. 깃발 객체 하나만 둔 전용 버킷
  bucket = google_storage_bucket.dr_dns_flag.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"
}

# switch-dns.sh (dr-failover.yml, environment dr-production 승인 후)가 깃발을 덮어쓴다
resource "google_storage_bucket_iam_member" "dr_dns_flag_switch" {
  bucket = google_storage_bucket.dr_dns_flag.name
  role   = "roles/storage.objectUser"
  member = google_service_account.dr_failover.member
}

resource "google_storage_bucket_object" "dr_dns_flag" {
  bucket        = google_storage_bucket.dr_dns_flag.name
  name          = "dr-flag"
  content       = "aws"
  content_type  = "text/plain"
  cache_control = "no-store" # 공개 객체 기본 캐시(1시간)가 걸리면 전환이 늦어진다

  # 처음 한 번만 만든다. 이후 값은 switch-dns.sh 가 바꾼다 — DR 중 apply 가 "aws" 로 되돌리면 안 된다
  lifecycle { ignore_changes = all }
}
