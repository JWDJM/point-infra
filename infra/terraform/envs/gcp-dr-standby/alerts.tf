# DR 판정 신호 알림 — GCP 경로 (Cloud Monitoring, #303)
# AWS 리전 장애 때는 AWS 안의 알림(Alertmanager → Slack, CloudWatch → SNS → Slack)이 오지 않는다.
#   2026-12-11 KST DR 전체 훈련(FIS 서브넷 차단 60분): AWS 경로 알림 0건, 첫 알림은 복구 2분 뒤 "Slack 전송 실패" (#438)
# → 장애를 판정하는 신호는 AWS 밖(GCP)에서 보고, AWS 를 거치지 않고(Slack 직접 · 이메일) 받는다. AWS 를 참조하지 않는다 (ADR-0010)
# 평시부터 standby 에 둔다 — DR 때 만들면 이미 늦다

# ---------- 알림 채널: 이메일 ----------
# 주소는 레포가 public 이라 코드에 쓰지 않는다 → GitHub Secrets DR_ALERT_EMAILS(JSON 목록 — Variables 는 Actions 로그에 값이 찍혀 공개된다) → TF_VAR_dr_alert_emails
# 비어 있으면 채널 없이 알림 정책만 만든다 (콘솔 Monitoring → Alerting 에서는 보인다)
resource "google_monitoring_notification_channel" "dr_email" {
  count = nonsensitive(length(var.dr_alert_emails))

  project      = var.project_id
  display_name = "DR 알림 메일 ${count.index + 1}"
  type         = "email"
  labels       = { email_address = var.dr_alert_emails[count.index] }
}

# ---------- 알림 채널: Slack ----------
# Slack 은 AWS 밖이라 리전 장애와 무관하다. 이메일은 Slack 이 안 될 때를 위한 두 번째 길
# Cloud Monitoring 이 Slack 앱(봇) 토큰으로 직접 보낸다 — 봇(chat:write)을 채널에 초대해 둔다
# 토큰은 GitHub Secrets DR_SLACK_BOT_TOKEN → TF_VAR_dr_alert_slack_token. 비어 있으면 Slack 채널을 만들지 않는다
resource "google_monitoring_notification_channel" "dr_slack" {
  count = nonsensitive(var.dr_alert_slack_token != "") ? 1 : 0

  project      = var.project_id
  display_name = "DR 알림 Slack ${var.dr_alert_slack_channel}"
  type         = "slack"
  labels       = { channel_name = var.dr_alert_slack_channel }

  sensitive_labels {
    auth_token = var.dr_alert_slack_token
  }
}

locals {
  dr_alert_channels = concat(
    google_monitoring_notification_channel.dr_email[*].id,
    google_monitoring_notification_channel.dr_slack[*].id,
  )
  dr_sql_alert_filter = "resource.type=\"cloudsql_database\" AND resource.label.database_id=\"${local.dr_sql_database_id}\""
  # 대시보드 "열린 알림" 위젯(incidentList)은 alertPolicies/{id} 형식만 받는다 — .name 은 projects/<id>/alertPolicies/{id}
  dr_alert_policy_names = [
    for p in [
      google_monitoring_alert_policy.site_down,
      google_monitoring_alert_policy.replication_stalled,
      google_monitoring_alert_policy.vpn_all_down,
      google_monitoring_alert_policy.sql_disk_high,
    ] : replace(p.name, "/^projects/[^/]+//", "")
  ]
  dr_runbook_url = "https://github.com/JWDJM/point-infra/blob/main/docs/06-disaster-recovery/dr-runbook.md"
}

# ---------- ① 외부 접속 확인 (Uptime Check) ----------
# 사용자와 같은 길로 prod 주소에 접속해 본다 — DNS 가 AWS 면 AWS 를, DR 전환 뒤면 GCP 를 본다
# 3개 지역에서 1분마다. 한 지역의 네트워크 문제로 울리지 않게 "2개 이상 지역이 3분 연속 실패" 일 때만 알린다
resource "google_monitoring_uptime_check_config" "site" {
  project          = var.project_id
  display_name     = "point-site-health"
  period           = "60s"
  timeout          = "10s"
  selected_regions = ["ASIA_PACIFIC", "USA_OREGON", "EUROPE"]

  http_check {
    path         = "/api/health"
    port         = 443
    use_ssl      = true
    validate_ssl = true
    accepted_response_status_codes {
      status_class = "STATUS_CLASS_2XX"
    }
  }

  monitored_resource {
    type = "uptime_url"
    labels = {
      project_id = var.project_id
      host       = var.dr_domain
    }
  }
}

resource "google_monitoring_alert_policy" "site_down" {
  project      = var.project_id
  display_name = "[P1] 서비스 외부 접속 실패 — 2개 이상 지역 동시"
  combiner     = "OR"
  severity     = "CRITICAL"

  conditions {
    display_name = "Uptime Check 실패 지역 2개 이상"
    condition_threshold {
      filter          = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" AND metric.label.check_id=\"${google_monitoring_uptime_check_config.site.uptime_check_id}\" AND resource.type=\"uptime_url\""
      comparison      = "COMPARISON_GT"
      threshold_value = 1 # 실패 지역 수 > 1 → 2개 이상
      # 0s = 한 회차(60초 주기)에 2개 지역 이상이 동시에 실패하면 바로 (2026-12-14 전체 훈련: 3분 기준은 5~7분 뒤 도착). 한 지역 흔들림은 위 > 1 로 거른다
      duration = "0s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_NEXT_OLDER"
        cross_series_reducer = "REDUCE_COUNT_FALSE" # 지역별 결과 중 실패(false) 개수
        group_by_fields      = ["resource.label.host"]
      }
      trigger { count = 1 }
    }
  }

  notification_channels = local.dr_alert_channels
  alert_strategy { auto_close = "1800s" }

  documentation {
    mime_type = "text/markdown"
    content   = <<-EOT
      사용자가 prod 주소(${var.dr_domain})에 접속하지 못한다. AWS 쪽 알림은 리전 장애 때 오지 않을 수 있다.
      1. AWS 상태 확인: AWS Health Dashboard, ALB·EKS 콘솔
      2. DR 판정 기준·전환 절차: [DR runbook](${local.dr_runbook_url})
      DR 전환 뒤에 울리면 GCP 쪽(GKE Gateway·인증서·파드)을 본다.
    EOT
  }
}

# ---------- ② 복제 신호 (RDS → Cloud SQL 논리 복제) ----------
# RDS pg_cron 이 dr_heartbeat 를 1초마다 갱신 → 복제가 살아 있으면 point DB 에 초당 약 1건 commit (cdc/publication.sql)
# 2분 동안 초당 0.2건 미만이면 복제가 멈춘 것: RDS·VPN 장애, 구독 끊김
# Cloud SQL 승격(DR 전환) 뒤에는 구독을 지우므로 울리는 것이 정상 — 앱 쓰기가 시작되면 다시 0.2 를 넘는다
resource "google_monitoring_alert_policy" "replication_stalled" {
  project      = var.project_id
  display_name = "[P1] DR 복제 멈춤 — Cloud SQL point DB commit 2분 정지"
  combiner     = "OR"
  severity     = "CRITICAL"

  conditions {
    display_name = "point DB commit/s < 0.2 (2분)"
    condition_threshold {
      filter          = "${local.dr_sql_alert_filter} AND metric.type=\"cloudsql.googleapis.com/database/postgresql/transaction_count\" AND metric.label.database=\"point\""
      comparison      = "COMPARISON_LT"
      threshold_value = 0.2
      duration        = "120s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_RATE"
        cross_series_reducer = "REDUCE_SUM"
        group_by_fields      = ["resource.label.database_id"]
      }
      trigger { count = 1 }
    }
  }

  notification_channels = local.dr_alert_channels
  alert_strategy { auto_close = "1800s" }

  documentation {
    mime_type = "text/markdown"
    content   = <<-EOT
      RDS → Cloud SQL 복제가 2분 넘게 멈췄다 (dr_heartbeat 갱신 없음). RPO 가 계속 늘어난다.
      1. 외부 접속 알림도 같이 울렸나 → 같이 울리면 AWS 장애 가능성
      2. VPN 터널 상태, RDS 상태, Cloud SQL `pg_stat_subscription`
      3. DR 전환(구독 해제) 직후라면 정상 — 앱 쓰기가 시작되면 해결된다
      [DR runbook](${local.dr_runbook_url})
    EOT
  }
}

# ---------- ③ VPN 터널 전부 끊김 (복제 경로) ----------
# 터널 4개(shared-vpn, #265)가 모두 끊기면 복제도 멈춘다. 터널이 없으면 지표가 없어 울리지 않는다
resource "google_monitoring_alert_policy" "vpn_all_down" {
  project      = var.project_id
  display_name = "[P2] DR VPN 터널 전부 끊김 — 3분"
  combiner     = "OR"
  severity     = "WARNING"

  conditions {
    display_name = "연결된 VPN 터널 수 < 1 (3분)"
    condition_threshold {
      filter          = "metric.type=\"vpn.googleapis.com/tunnel_established\" AND resource.type=\"vpn_gateway\""
      comparison      = "COMPARISON_LT"
      threshold_value = 1
      duration        = "180s"
      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_MAX"
        cross_series_reducer = "REDUCE_SUM"
        group_by_fields      = ["resource.label.project_id"]
      }
      trigger { count = 1 }
    }
  }

  notification_channels = local.dr_alert_channels
  alert_strategy { auto_close = "1800s" }

  documentation {
    mime_type = "text/markdown"
    content   = <<-EOT
      AWS ↔ GCP VPN 터널 4개가 모두 끊겼다 → 복제가 멈춘다. 복제 멈춤 알림과 같이 본다.
      AWS 쪽(VGW·고객 게이트웨이)과 GCP Cloud Router BGP 상태를 확인한다.
    EOT
  }
}

# ---------- ④ Cloud SQL 디스크 ----------
# 디스크가 차면 복제 적용이 멈추고, 승격 뒤에는 쓰기가 실패한다
resource "google_monitoring_alert_policy" "sql_disk_high" {
  project      = var.project_id
  display_name = "[P2] DR Cloud SQL 디스크 80% 초과 — 5분"
  combiner     = "OR"
  severity     = "WARNING"

  # 지표 원본은 0~1 비율 → PromQL 로 ×100 해서 알림 값도 % 로 보이게 한다 (0.81 이 아니라 81)
  conditions {
    display_name = "디스크 사용률 > 80% (5분)"
    condition_prometheus_query_language {
      query               = "100 * cloudsql_googleapis_com:database_disk_utilization{monitored_resource=\"cloudsql_database\", database_id=\"${local.dr_sql_database_id}\"} > 80"
      duration            = "300s"
      evaluation_interval = "60s"
    }
  }

  notification_channels = local.dr_alert_channels
  alert_strategy { auto_close = "1800s" }

  documentation {
    mime_type = "text/markdown"
    content   = "DR Cloud SQL 디스크가 80% 를 넘었다. 디스크 자동 증가 설정과 큰 테이블(point_ledger)을 확인한다."
  }
}
