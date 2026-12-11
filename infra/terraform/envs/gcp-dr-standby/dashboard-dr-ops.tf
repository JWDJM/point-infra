# DR 운영 상황판 — DR 전환 뒤(GKE·Gateway 가 생긴 뒤) 보는 대시보드 (#303)
# - 평시 상황판(monitoring.tf)과 같이 standby 에 평시부터 둔다: DR 때 만들면 늦고, AWS 와 무관하다 (ADR-0010)
# - 평시에는 GKE·Gateway 가 없어 ②③ 이 비어 있는 것이 정상
# - 맨 위 요약 줄: 숫자 카드(Scorecard) 6개 — 기준을 넘으면 노랑·빨강. 장애 때 "지금 몇이고 정상인가" 를 한눈에
# - 그 아래 Z 패턴(좌상 → 우상 → 다음 줄 좌 → 우)으로 읽는 순서 = 번호 순서: ① 지금 상태(외부 접속·열린 알림) → ② 사용자 요청 → ③ GKE → ④ Cloud SQL
# - GCP 기본 수집 지표만 쓴다 (추가 설치 없음). 서비스별 p95·5xx(Managed Prometheus)는 #303 다음 단계
# - 지표 이름은 2026-12-11 KST 훈련 뒤 떠 있던 DR GKE 에서 실제 값으로 확인했다

locals {
  dr_gke_cluster_name = "point-dr-gke" # envs/gcp-dr-compute main.tf module.gke name
  dr_app_namespace    = "point"
  dr_gke_filter       = "resource.label.\"cluster_name\"=\"${local.dr_gke_cluster_name}\" resource.label.\"namespace_name\"=\"${local.dr_app_namespace}\""
  dr_lb_filter        = "resource.type=\"https_lb_rule\""

  # 요약 카드(Scorecard)용 PromQL — 비율 지표는 ×100 해 % 로 보인다
  dr_prom_lb    = "loadbalancing_googleapis_com:https_request_count{monitored_resource=\"https_lb_rule\"}"
  dr_prom_lb5   = "loadbalancing_googleapis_com:https_request_count{monitored_resource=\"https_lb_rule\", response_code_class=\"500\"}"
  dr_prom_sql   = "monitored_resource=\"cloudsql_database\", database_id=\"${local.dr_sql_database_id}\""
  dr_prom_spark = { sparkChartType = "SPARK_LINE" }
}

resource "google_monitoring_dashboard" "dr_ops" {
  project = var.project_id

  dashboard_json = jsonencode({
    displayName = "Point DR - 운영 상황판 (전환 후)"
    mosaicLayout = {
      columns = 12
      tiles = [
        # ---------- 요약 줄 — 지금 숫자와 색(초록 정상 · 노랑 주의 · 빨강 위험)으로 한눈에. 아래 그래프는 원인 찾기용 ----------
        {
          xPos = 0, yPos = 0, width = 2, height = 3
          widget = {
            title = "외부 접속 성공 %"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "100 * avg(avg_over_time(monitoring_googleapis_com:uptime_check_check_passed{monitored_resource=\"uptime_url\", check_id=\"${google_monitoring_uptime_check_config.site.uptime_check_id}\"}[5m]))" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 100, color = "YELLOW", direction = "BELOW" }, # 한 지역이라도 실패
                { value = 67, color = "RED", direction = "BELOW" },     # 2개 지역 이상 실패 = P1 알림 기준
              ]
            }
          }
        },
        {
          xPos = 2, yPos = 0, width = 2, height = 3
          widget = {
            title = "5xx 비율 %"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "100 * (sum(rate(${local.dr_prom_lb5}[5m])) or vector(0)) / sum(rate(${local.dr_prom_lb}[5m]))" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 1, color = "YELLOW", direction = "ABOVE" }, # Prometheus PointServiceErrorRateHigh 와 같은 1%
                { value = 5, color = "RED", direction = "ABOVE" },
              ]
            }
          }
        },
        {
          xPos = 4, yPos = 0, width = 2, height = 3
          widget = {
            title = "응답 p95 (ms)"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "histogram_quantile(0.95, sum by (le) (rate(loadbalancing_googleapis_com:https_total_latencies_bucket{monitored_resource=\"https_lb_rule\"}[5m])))" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 300, color = "YELLOW", direction = "ABOVE" }, # 앱 SLO 300ms (PointServiceLatencyHigh)
                { value = 1000, color = "RED", direction = "ABOVE" },
              ]
            }
          }
        },
        {
          xPos = 6, yPos = 0, width = 2, height = 3
          widget = {
            title = "재시작 (최근 10분)"
            scorecard = {
              timeSeriesQuery = { prometheusQuery = "sum(increase(kubernetes_io:container_restart_count{monitored_resource=\"k8s_container\", cluster_name=\"${local.dr_gke_cluster_name}\", namespace_name=\"${local.dr_app_namespace}\"}[10m]))" }
              sparkChartView  = local.dr_prom_spark
              thresholds = [
                { value = 0.5, color = "YELLOW", direction = "ABOVE" }, # 1번이라도
                { value = 3, color = "RED", direction = "ABOVE" },      # 반복 = CrashLoop·OOM 의심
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
                { value = 90, color = "RED", direction = "ABOVE" }, # 승격 뒤 단일 DB 가 전부 받는다 (#392)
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
        # ① 좌상단 — 사용자가 들어올 수 있나 (DNS 를 따라간다: 전환 뒤에는 GCP 를 본다)
        {
          xPos = 0, yPos = 3, width = 6, height = 4
          widget = {
            title = "① 외부 접속 — 지역별 성공 비율 (1 = 정상)"
            xyChart = {
              dataSets = [{
                plotType       = "LINE"
                legendTemplate = "$${metric.labels.checker_location}"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "metric.type=\"monitoring.googleapis.com/uptime_check/check_passed\" metric.label.\"check_id\"=\"${google_monitoring_uptime_check_config.site.uptime_check_id}\""
                    aggregation = {
                      alignmentPeriod    = "60s"
                      perSeriesAligner   = "ALIGN_FRACTION_TRUE"
                      crossSeriesReducer = "REDUCE_MEAN"
                      groupByFields      = ["metric.label.checker_location"]
                    }
                  }
                }
              }]
              yAxis = { label = "성공 비율", scale = "LINEAR" }
            }
          }
        },
        # ② 둘째 줄 왼쪽 — 사용자 요청: 응답 코드별 요청 수 (5xx 가 늘면 앱·DB 문제)
        {
          xPos = 0, yPos = 7, width = 6, height = 4
          widget = {
            title = "② 사용자 요청 — 응답 코드별 req/s (GKE Gateway)"
            xyChart = {
              dataSets = [{
                plotType       = "STACKED_AREA"
                legendTemplate = "$${metric.labels.response_code_class}xx"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "${local.dr_lb_filter} metric.type=\"loadbalancing.googleapis.com/https/request_count\""
                    aggregation = {
                      alignmentPeriod    = "60s"
                      perSeriesAligner   = "ALIGN_RATE"
                      crossSeriesReducer = "REDUCE_SUM"
                      groupByFields      = ["metric.label.response_code_class"]
                    }
                  }
                }
              }]
              yAxis = { label = "req/s", scale = "LINEAR" }
            }
          }
        },
        # ② 둘째 줄 오른쪽 — 응답 시간 p95 (사용자 체감)
        {
          xPos = 6, yPos = 7, width = 6, height = 4
          widget = {
            title = "② 응답 시간 p95 — 사용자 체감 (Gateway 전체 구간, ms)"
            xyChart = {
              dataSets = [{
                plotType       = "LINE"
                legendTemplate = "p95"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "${local.dr_lb_filter} metric.type=\"loadbalancing.googleapis.com/https/total_latencies\""
                    aggregation = {
                      alignmentPeriod    = "60s"
                      perSeriesAligner   = "ALIGN_DELTA"
                      crossSeriesReducer = "REDUCE_PERCENTILE_95"
                    }
                  }
                }
              }]
              yAxis = { label = "ms", scale = "LINEAR" }
            }
          }
        },
        # ① 우상단 — 지금 울리고 있는 DR 알림 (alerts.tf)
        {
          xPos = 6, yPos = 3, width = 6, height = 4
          widget = {
            title = "① 지금 열린 DR 알림"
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
        # ③ GKE — 파드별 CPU (core)
        {
          xPos = 0, yPos = 11, width = 4, height = 4
          widget = {
            title = "③ 파드 CPU (core) — point 네임스페이스"
            xyChart = {
              dataSets = [{
                plotType       = "LINE"
                legendTemplate = "$${resource.labels.container_name}"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "resource.type=\"k8s_container\" ${local.dr_gke_filter} metric.type=\"kubernetes.io/container/cpu/core_usage_time\""
                    aggregation = {
                      alignmentPeriod    = "60s"
                      perSeriesAligner   = "ALIGN_RATE"
                      crossSeriesReducer = "REDUCE_SUM"
                      groupByFields      = ["resource.label.container_name"]
                    }
                  }
                }
              }]
              yAxis = { label = "core", scale = "LINEAR" }
            }
          }
        },
        # ③ GKE — 파드별 메모리
        {
          xPos = 4, yPos = 11, width = 4, height = 4
          widget = {
            title = "③ 파드 메모리 (MiB) — point 네임스페이스"
            xyChart = {
              dataSets = [{
                plotType       = "LINE"
                legendTemplate = "$${resource.labels.container_name}"
                timeSeriesQuery = {
                  prometheusQuery = "sum by (container_name) (kubernetes_io:container_memory_used_bytes{monitored_resource=\"k8s_container\", cluster_name=\"${local.dr_gke_cluster_name}\", namespace_name=\"${local.dr_app_namespace}\", memory_type=\"non-evictable\"}) / 1024 / 1024"
                }
              }]
              yAxis = { label = "MiB", scale = "LINEAR" }
            }
          }
        },
        # ③ GKE — 재시작 (늘면 CrashLoop·OOM 의심)
        {
          xPos = 8, yPos = 11, width = 4, height = 4
          widget = {
            title = "③ 컨테이너 재시작 횟수 (분당) — 0 이 정상"
            xyChart = {
              dataSets = [{
                plotType       = "STACKED_BAR"
                legendTemplate = "$${resource.labels.container_name}"
                timeSeriesQuery = {
                  timeSeriesFilter = {
                    filter = "resource.type=\"k8s_container\" ${local.dr_gke_filter} metric.type=\"kubernetes.io/container/restart_count\""
                    aggregation = {
                      alignmentPeriod    = "60s"
                      perSeriesAligner   = "ALIGN_DELTA"
                      crossSeriesReducer = "REDUCE_SUM"
                      groupByFields      = ["resource.label.container_name"]
                    }
                  }
                }
              }]
              yAxis = { label = "restarts", scale = "LINEAR" }
            }
          }
        },
        # ③ GKE — 노드 CPU (노드 2대 고정 → 꽉 차면 Pending, #392)
        {
          xPos = 0, yPos = 15, width = 6, height = 4
          widget = {
            title = "③ 노드 CPU 사용률 (%) — 노드별"
            xyChart = {
              dataSets = [{
                plotType       = "LINE"
                legendTemplate = "$${metric.labels.node_name}"
                timeSeriesQuery = {
                  prometheusQuery = "100 * kubernetes_io:node_cpu_allocatable_utilization{monitored_resource=\"k8s_node\", cluster_name=\"${local.dr_gke_cluster_name}\"}"
                }
              }]
              yAxis = { label = "%", scale = "LINEAR" }
            }
          }
        },
        # ④ Cloud SQL (승격 후 단일 DB 가 전부 받는다) — CPU % · 연결 수
        {
          xPos = 6, yPos = 15, width = 6, height = 4
          widget = {
            title = "④ Cloud SQL CPU (%) · 디스크 (%)"
            xyChart = {
              dataSets = [
                {
                  plotType        = "LINE"
                  legendTemplate  = "CPU %"
                  timeSeriesQuery = { prometheusQuery = "100 * cloudsql_googleapis_com:database_cpu_utilization{monitored_resource=\"cloudsql_database\", database_id=\"${local.dr_sql_database_id}\"}" }
                },
                {
                  plotType        = "LINE"
                  legendTemplate  = "디스크 %"
                  timeSeriesQuery = { prometheusQuery = "100 * cloudsql_googleapis_com:database_disk_utilization{monitored_resource=\"cloudsql_database\", database_id=\"${local.dr_sql_database_id}\"}" }
                }
              ]
              yAxis = { label = "%", scale = "LINEAR" }
            }
          }
        },
        # ④ Cloud SQL — 연결 수 · point DB commit/s (승격 뒤 앱 쓰기량)
        {
          xPos = 0, yPos = 19, width = 12, height = 4
          widget = {
            title = "④ Cloud SQL 연결 수 · point DB commit/s (승격 뒤 = 앱 쓰기량)"
            xyChart = {
              dataSets = [
                {
                  plotType       = "LINE"
                  legendTemplate = "연결 수"
                  targetAxis     = "Y1"
                  timeSeriesQuery = {
                    timeSeriesFilter = {
                      filter = "${local.dr_sql_filter} metric.type=\"cloudsql.googleapis.com/database/postgresql/num_backends\""
                      aggregation = {
                        alignmentPeriod    = "60s"
                        perSeriesAligner   = "ALIGN_MEAN"
                        crossSeriesReducer = "REDUCE_SUM"
                      }
                    }
                  }
                },
                {
                  plotType       = "LINE"
                  legendTemplate = "point DB commit/s"
                  targetAxis     = "Y2"
                  timeSeriesQuery = {
                    timeSeriesFilter = {
                      filter = "${local.dr_sql_filter} metric.type=\"cloudsql.googleapis.com/database/postgresql/transaction_count\" metric.label.\"database\"=\"point\""
                      aggregation = {
                        alignmentPeriod    = "60s"
                        perSeriesAligner   = "ALIGN_RATE"
                        crossSeriesReducer = "REDUCE_SUM"
                      }
                    }
                  }
                }
              ]
              yAxis  = { label = "connections", scale = "LINEAR" }
              y2Axis = { label = "commit/s", scale = "LINEAR" }
            }
          }
        }
      ]
    }
  })
}
