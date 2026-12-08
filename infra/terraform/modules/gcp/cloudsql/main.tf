# Cloud SQL for PostgreSQL 16 — 사설 IP 전용, 논리 복제 구독자 (ADR-0020)
# 계정·비밀번호·구독(dr_subscription)은 Terraform 밖 (state 에 평문이 남지 않게 — app-roles.sql, cdc/subscription.sql)

resource "google_sql_database_instance" "this" {
  #checkov:skip=CKV_GCP_79:PostgreSQL 16 고정 — RDS 와 같은 메이저여야 논리 복제·DR 이 맞는다 (ADR-0006, 0013)
  name                = var.name
  region              = var.region
  database_version    = var.database_version
  deletion_protection = var.deletion_protection
  depends_on          = [var.psa_connection]

  settings {
    edition                     = "ENTERPRISE"
    tier                        = var.tier
    availability_type           = "ZONAL"
    disk_type                   = "PD_SSD"
    disk_size                   = var.disk_size_gb
    disk_autoresize             = true
    deletion_protection_enabled = var.deletion_protection
    backup_configuration {
      enabled                        = true
      start_time                     = "18:00"
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7
      backup_retention_settings {
        retained_backups = var.backup_retention_days
        retention_unit   = "COUNT"
      }
    }
    ip_configuration {
      ipv4_enabled    = false
      private_network = var.network_id
      ssl_mode        = "ENCRYPTED_ONLY"
    }
    database_flags {
      name  = "cloudsql.logical_decoding"
      value = "on"
    }
    maintenance_window {
      day  = 7
      hour = 18
    }
    insights_config {
      query_insights_enabled = true
    }
    user_labels = var.labels
  }

  # DR 데이터 원본 — Terraform 으로 지우거나 재생성하는 plan 을 막는다 (AGENTS 레포 규칙, #281)
  lifecycle {
    prevent_destroy = true
  }
}
resource "google_sql_database" "this" {
  name      = var.database_name
  instance  = google_sql_database_instance.this.name
  charset   = "UTF8"
  collation = "en_US.UTF8"
}
