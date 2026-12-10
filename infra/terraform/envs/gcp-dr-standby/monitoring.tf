# DR 평시 상황판 (Cloud Monitoring 대시보드, #303)
# - 콘솔 수동 금지(NFR-10), 평시 상시 존재, AWS 무관(ADR-0010)
# - Z 패턴 배치: 중요도 순 좌상(①)→우상(②)→좌하(③)→우하(④), mosaicLayout 12칸
# - 알림(알람 정책)은 본 파일 범위 밖 — #303 본체에서 별도 작성
locals {
  dr_sql_database_id = "${var.project_id}:${module.cloudsql.instance_name}"
  dr_sql_filter      = "resource.type=\"cloudsql_database\" resource.label.\"database_id\"=\"${local.dr_sql_database_id}\""
}

resource "google_monitoring_dashboard" "dr_standby" {
  project = var.project_id

  dashboard_json = jsonencode({
    displayName = "Point DR - 평시 상황판 (standby)"
    mosaicLayout = {
      columns = 12
      tiles = [
        # ① 좌상단 — 가장 먼저 보는 자리: 복제가 살아있나
        {
          xPos = 0, yPos = 0, width = 6, height = 4
          widget = {
            title = "① 복제 신호 — Cloud SQL 쓰기 ops/s (2분 이상 0 → 복제 끊김 의심)"
            xyChart = {
              dataSets = [{
                plotType = "LINE"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "${local.dr_sql_filter} metric.type=\"cloudsql.googleapis.com/database/disk/write_ops_count\""
                    aggregation = {
                      alignmentPeriod  = "60s"
                      perSeriesAligner = "ALIGN_RATE"
                    }
                  }
                }
              }]
              timeshiftDuration = "0s"
              yAxis             = { label = "ops/s", scale = "LINEAR" }
            }
          }
        },
        # ② 우상단 — 복제 경로: VPN 터널 4개 UP 인가 (1=up, 0=down)
        {
          xPos = 6, yPos = 0, width = 6, height = 4
          widget = {
            title = "② VPN 터널 상태 (터널별, 1=UP · 4개 유지)"
            xyChart = {
              dataSets = [{
                plotType = "LINE"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "metric.type=\"vpn.googleapis.com/tunnel_established\""
                    aggregation = {
                      alignmentPeriod  = "60s"
                      perSeriesAligner = "ALIGN_MAX"
                    }
                  }
                }
              }]
              yAxis = { label = "established", scale = "LINEAR" }
            }
          }
        },
        # ③ 좌하단 — 용량: CPU · 연결 수
        {
          xPos = 0, yPos = 4, width = 6, height = 4
          widget = {
            title = "③ Cloud SQL CPU 사용률 · 연결 수"
            xyChart = {
              dataSets = [
                {
                  plotType       = "LINE"
                  legendTemplate = "CPU 사용률"
                  targetAxis     = "Y1"
                  timeSeriesQuery = {
                    timeSeriesFilter = {
                      filter = "${local.dr_sql_filter} metric.type=\"cloudsql.googleapis.com/database/cpu/utilization\""
                      aggregation = {
                        alignmentPeriod  = "60s"
                        perSeriesAligner = "ALIGN_MEAN"
                      }
                    }
                  }
                },
                {
                  plotType       = "LINE"
                  legendTemplate = "연결 수"
                  targetAxis     = "Y2"
                  timeSeriesQuery = {
                    timeSeriesFilter = {
                      filter = "${local.dr_sql_filter} metric.type=\"cloudsql.googleapis.com/database/postgresql/num_backends\""
                      aggregation = {
                        alignmentPeriod  = "60s"
                        perSeriesAligner = "ALIGN_MEAN"
                      }
                    }
                  }
                }
              ]
              yAxis  = { label = "CPU (0~1)", scale = "LINEAR" }
              y2Axis = { label = "connections", scale = "LINEAR" }
            }
          }
        },
        # ④ 우하단 — 느리게 변하는 디스크
        {
          xPos = 6, yPos = 4, width = 6, height = 4
          widget = {
            title = "④ Cloud SQL 디스크 사용률"
            xyChart = {
              dataSets = [{
                plotType = "LINE"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "${local.dr_sql_filter} metric.type=\"cloudsql.googleapis.com/database/disk/utilization\""
                    aggregation = {
                      alignmentPeriod  = "60s"
                      perSeriesAligner = "ALIGN_MEAN"
                    }
                  }
                }
              }]
              yAxis = { label = "disk (0~1)", scale = "LINEAR" }
            }
          }
        }
      ]
    }
  })
}
