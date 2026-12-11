# DR 평시 상황판 (Cloud Monitoring 대시보드, #303)
# - 콘솔 수동 금지(NFR-10), 평시 상시 존재, AWS 무관(ADR-0010)
# - 이 화면이 답하는 질문: "지금 DR 로 넘어가면 바로 받을 수 있나?" — 복제가 살아 있나, 복제 길(VPN)이 열려 있나, DB 에 여유가 있나
# - 맨 위 요약 줄: 숫자 카드 6개, 기준을 넘으면 노랑·빨강 (기준은 alerts.tf 알림과 같다)
# - 그 아래 Z 패턴(좌상 → 우상 → 다음 줄 좌 → 우), 읽는 순서 = 번호 순서: ① 복제 → ② 복제 길(VPN) → ③ DB 세션 → ④ DB 용량
# - 지표·PromQL 은 2026-12-11 KST 실제 값으로 확인했다 (훈련 전 평시: 구독 세션 1 · commit 약 1.3/s, 훈련 뒤: 구독 0 · 앱 세션 60)
locals {
  dr_sql_database_id = "${var.project_id}:${module.cloudsql.instance_name}"

  # DB 세션 종류 — 앱은 JDBC 기본 이름("PostgreSQL JDBC Driver")으로 붙고, 복제 구독 작업자는 이름 없이 붙어 by_application 에 안 잡힌다
  #   → 복제 구독 세션 = point DB 전체 − 앱 세션. 수집 시점이 어긋나면 음수가 나와 0 아래는 자른다
  dr_prom_point_sessions = "sum(cloudsql_googleapis_com:database_postgresql_num_backends{${local.dr_prom_sql}, database=\"point\"})"
  dr_prom_app_sessions   = "(sum(cloudsql_googleapis_com:database_postgresql_num_backends_by_application{${local.dr_prom_sql}, application=\"PostgreSQL JDBC Driver\"}) or vector(0))"
  dr_prom_sub_sessions   = "clamp_min(${local.dr_prom_point_sessions} - ${local.dr_prom_app_sessions}, 0)"
  dr_prom_commit_rate    = "sum(rate(cloudsql_googleapis_com:database_postgresql_transaction_count{${local.dr_prom_sql}, database=\"point\"}[2m]))"
}

resource "google_monitoring_dashboard" "dr_standby" {
  project = var.project_id

  dashboard_json = jsonencode({
    displayName = "Point DR - 평시 상황판 (standby)"
    mosaicLayout = {
      columns = 12
      tiles = [
        # ---------- 요약 줄 — 6개가 모두 초록이면 DR 대기 정상 ----------
        {
          xPos = 0, yPos = 0, width = 2, height = 3
          widget = {
            title = "복제 신호 (commit/s)"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = local.dr_prom_commit_rate }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 0.5, color = "YELLOW", direction = "BELOW" },
                { value = 0.2, color = "RED", direction = "BELOW" }, # P1 복제 멈춤 알림 기준
              ]
            }
          }
        },
        {
          xPos = 2, yPos = 0, width = 2, height = 3
          widget = {
            title = "복제 구독 세션 (1 = 정상)"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = local.dr_prom_sub_sessions }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 1, color = "RED", direction = "BELOW" }, # 0 = 구독 작업자가 없다 (구독 끊김·DR 승격 후)
              ]
            }
          }
        },
        {
          xPos = 4, yPos = 0, width = 2, height = 3
          widget = {
            title = "VPN 터널 UP (4 = 정상)"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "sum(vpn_googleapis_com:tunnel_established{monitored_resource=\"vpn_gateway\"})" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 4, color = "YELLOW", direction = "BELOW" }, # 이중화가 깨짐 — 복제는 계속된다
                { value = 1, color = "RED", direction = "BELOW" },    # 복제 길이 끊김 (P2 알림)
              ]
            }
          }
        },
        {
          xPos = 6, yPos = 0, width = 2, height = 3
          widget = {
            title = "서비스 외부 접속 %"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "100 * avg(avg_over_time(monitoring_googleapis_com:uptime_check_check_passed{monitored_resource=\"uptime_url\", check_id=\"${google_monitoring_uptime_check_config.site.uptime_check_id}\"}[5m]))" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 100, color = "YELLOW", direction = "BELOW" },
                { value = 67, color = "RED", direction = "BELOW" }, # 2개 지역 이상 실패 = P1 — DR 판정 시작
              ]
            }
          }
        },
        {
          xPos = 8, yPos = 0, width = 2, height = 3
          widget = {
            title = "Cloud SQL CPU %"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "100 * cloudsql_googleapis_com:database_cpu_utilization{${local.dr_prom_sql}}" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 70, color = "YELLOW", direction = "ABOVE" },
                { value = 90, color = "RED", direction = "ABOVE" },
              ]
            }
          }
        },
        {
          xPos = 10, yPos = 0, width = 2, height = 3
          widget = {
            title = "Cloud SQL 디스크 %"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "100 * cloudsql_googleapis_com:database_disk_utilization{${local.dr_prom_sql}}" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 70, color = "YELLOW", direction = "ABOVE" },
                { value = 80, color = "RED", direction = "ABOVE" }, # P2 알림 기준
              ]
            }
          }
        },

        # ---------- 지금 열린 알림 · 세션 읽는 법 ----------
        {
          xPos = 0, yPos = 3, width = 6, height = 4
          widget = {
            title = "지금 열린 DR 알림"
            incidentList = {
              policyNames = [
                google_monitoring_alert_policy.site_down.name,
                google_monitoring_alert_policy.replication_stalled.name,
                google_monitoring_alert_policy.vpn_all_down.name,
                google_monitoring_alert_policy.sql_disk_high.name,
              ]
            }
          }
        },
        {
          xPos = 6, yPos = 3, width = 6, height = 4
          widget = {
            title = "읽는 법 — DB 세션 종류"
            text = {
              format  = "MARKDOWN"
              content = <<-EOT
                | 세션 | 누가 | 평시 | DR 전환 후 |
                |---|---|---|---|
                | **복제 구독** | RDS → Cloud SQL 논리 복제 작업자 (`dr_subscription`) | **1** — 0 이면 복제 끊김 | 0 (승격 때 구독 해제) |
                | **앱 (JDBC)** | user-service · point-command · point-query 커넥션 풀 | 0 (GKE 없음) | 파드 수 × 10 (Hikari 기본) |
                | **GCP 관리** | Cloud SQL 이 관리용으로 여는 내부 접속 (`cloudsqladmin`) | 1~3 | 1~3 — 무시 |

                DB 연결 한도(`max_connections`)는 Cloud SQL 메모리 기준 기본값 — 앱 파드가 늘면 한도에 닿을 수 있다 (#392).
                [DR runbook](https://github.com/JWDJM/point-infra/blob/main/docs/06-disaster-recovery/dr-runbook.md)
              EOT
            }
          }
        },

        # ① 복제 신호 추이 — RDS pg_cron 이 1초마다 heartbeat → 정상이면 약 1 commit/s 로 평평하다
        {
          xPos = 0, yPos = 7, width = 6, height = 4
          widget = {
            title = "① 복제 신호 — point DB commit/s (평평하게 약 1 = 정상, 0 으로 떨어지면 복제 멈춤)"
            xyChart = {
              dataSets = [{
                plotType        = "LINE"
                legendTemplate  = "commit/s"
                timeSeriesQuery = { prometheusQuery = local.dr_prom_commit_rate }
              }]
              thresholds = [{ value = 0.2, label = "복제 멈춤 기준" }]
              yAxis      = { label = "commit/s", scale = "LINEAR" }
            }
          }
        },
        # ② 복제 길 — 터널별로 쌓아서 4칸이 다 차 있으면 정상, 한 칸이라도 비면 그 터널 끊김
        {
          xPos = 6, yPos = 7, width = 6, height = 4
          widget = {
            title = "② VPN 터널 — 터널별 UP (4칸이 다 차 있으면 정상)"
            xyChart = {
              dataSets = [{
                plotType       = "STACKED_AREA"
                legendTemplate = "$${metric.labels.tunnel_name}"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "metric.type=\"vpn.googleapis.com/tunnel_established\""
                    aggregation = {
                      alignmentPeriod  = "60s"
                      perSeriesAligner = "ALIGN_MIN"
                    }
                  }
                }
              }]
              yAxis = { label = "UP 터널 수", scale = "LINEAR" }
            }
          }
        },
        # ③ DB 세션 — 종류별로 나눠 쌓는다 (합계 = 전체 연결 수)
        {
          xPos = 0, yPos = 11, width = 6, height = 4
          widget = {
            title = "③ DB 세션 — 종류별 (오른쪽 위 '읽는 법' 참고)"
            xyChart = {
              dataSets = [
                {
                  plotType        = "STACKED_AREA"
                  legendTemplate  = "복제 구독"
                  timeSeriesQuery = { prometheusQuery = local.dr_prom_sub_sessions }
                },
                {
                  plotType        = "STACKED_AREA"
                  legendTemplate  = "앱 (JDBC 커넥션 풀)"
                  timeSeriesQuery = { prometheusQuery = local.dr_prom_app_sessions }
                },
                {
                  plotType        = "STACKED_AREA"
                  legendTemplate  = "GCP 관리 (cloudsqladmin)"
                  timeSeriesQuery = { prometheusQuery = "sum(cloudsql_googleapis_com:database_postgresql_num_backends{${local.dr_prom_sql}, database=\"cloudsqladmin\"})" }
                }
              ]
              yAxis = { label = "세션 수", scale = "LINEAR" }
            }
          }
        },
        # ③ DB 세션 — 상태별 (point DB). idle in transaction 이 쌓이면 트랜잭션을 열고 안 닫는 앱 문제
        {
          xPos = 6, yPos = 11, width = 6, height = 4
          widget = {
            title = "③ point DB 세션 — 상태별 (active = 쿼리 중 · idle = 대기 · idle in transaction 이 쌓이면 이상)"
            xyChart = {
              dataSets = [{
                plotType        = "STACKED_AREA"
                legendTemplate  = "$${metric.labels.state}"
                timeSeriesQuery = { prometheusQuery = "sum by (state) (cloudsql_googleapis_com:database_postgresql_num_backends_by_state{${local.dr_prom_sql}, database=\"point\"})" }
              }]
              yAxis = { label = "세션 수", scale = "LINEAR" }
            }
          }
        },
        # ④ DB 용량 — 승격 전에 여유가 있어야 DR 때 버틴다
        {
          xPos = 0, yPos = 15, width = 12, height = 4
          widget = {
            title = "④ Cloud SQL 용량 — CPU % · 디스크 % (70 주의 · 80~90 위험)"
            xyChart = {
              dataSets = [
                {
                  plotType        = "LINE"
                  legendTemplate  = "CPU %"
                  timeSeriesQuery = { prometheusQuery = "100 * cloudsql_googleapis_com:database_cpu_utilization{${local.dr_prom_sql}}" }
                },
                {
                  plotType        = "LINE"
                  legendTemplate  = "디스크 %"
                  timeSeriesQuery = { prometheusQuery = "100 * cloudsql_googleapis_com:database_disk_utilization{${local.dr_prom_sql}}" }
                }
              ]
              thresholds = [{ value = 80, label = "디스크 알림 기준" }]
              yAxis      = { label = "%", scale = "LINEAR" }
            }
          }
        }
      ]
    }
  })
}
