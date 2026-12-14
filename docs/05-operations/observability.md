# 관측성 (Observability)

## 1. 스택

구성·접속·대시보드 상세는 [k8s/platform/monitoring/README](../../k8s/platform/monitoring/README.md). 로그 스택 결정은 ADR-0026.

| 신호 | 수집 | 저장 | 조회 | 비고 |
|---|---|---|---|---|
| Metrics | Prometheus (kube-prometheus-stack) — PodMonitor 로 앱 `/actuator/prometheus`(Micrometer), node-exporter, kube-state-metrics, redis-exporter(보상 Stream) | Prometheus TSDB — prod PVC 20Gi·보존 7일 (#269), dev emptyDir 12시간 (ADR-0028) | Grafana | 기록 규칙으로 p95·5xx 비율을 미리 계산 (`manifests/base/rules.yaml`) |
| Logs | Grafana Alloy (노드마다 DaemonSet, 파드 stdout) | Loki → S3 (`modules/aws/loki-storage`), 보존 7일 | Grafana (LogQL) | `level`·`traceId` 는 앱 로그가 JSON 일 때만 |
| CloudWatch 로그 S3 사본 (RDS·WAF·EKS) | RDS postgresql 로그 `/aws/rds/instance/<name>-pg/postgresql` · WAF 로그 `aws-waf-logs-point-<env>` · EKS 컨트롤 플레인 로그 `/aws/eks/<cluster>/cluster` (api·audit·authenticator) | 구독 필터 → Firehose `point-<env>-{rds,waf,eks}-logs` → 로그 아카이브 `cwlogs/{rds,waf,eks}/YYYY/MM/DD/` (JSON Lines gzip, UTC 날짜) — 버킷 보관 규칙을 따른다 (`modules/aws/log-firehose`, #463·#462·#464) | Athena `cwlogs` (§5) | CloudWatch 로그 그룹은 그대로 (Grafana 조회·알람). 전달 실패 원인은 `/aws/kinesisfirehose/<스트림>`. EKS 스트림은 30-cluster — 클러스터를 지우면 같이 지워진다 (S3 객체는 남는다) |
| 관리형 지표 | CloudWatch (RDS, ElastiCache, ALB) | CloudWatch | Grafana CloudWatch 데이터소스 (Pod Identity, 조회만) | RDS `OldestReplicationSlotLag`·`TransactionLogsDiskUsage` 포함. 1분 단위, 몇 분 늦게 보인다 |
| ALB 접근 로그 | ALB (요청마다 1줄, 5분 단위 파일) | S3 `point-platform-<env>-alb-logs` — dev 30일 삭제, prod 30일 뒤 Glacier Instant Retrieval·365일 삭제 (`envs/aws-<env>/20-data` `module.alb_logs`, #461) | Athena `alb_access_logs` (§5) | Gateway `LoadBalancerConfiguration` 의 `loadBalancerAttributes` 로 켠다. 장애·스캔 조사용 장기 보관 — 실시간 지표는 CloudWatch |
| 알람 | Prometheus 알람 규칙 | Alertmanager (prod 만, 2개·AZ 분산·PDB #449, PVC 1Gi) | Slack `#point-alert` (Alertmanager Incoming Webhook, prod 만, #200) · Alertmanager 화면 · Grafana `ALERTS` | P1·P2 전부, P3 는 Point 알람만. 웹훅 URL 은 Secrets Manager `point-prod/alertmanager` → ExternalSecret `alertmanager-slack`. CloudWatch 알람(아래 행)과 채널은 같고 경로는 다르다 |
| AWS 알림 | CloudWatch 알람 · AWS Budgets · AWS Backup 등 (규칙은 각 이슈) | SNS 토픽 `point-<env>-alerts` (KMS 고객 관리형 키) | Slack — Amazon Q Developer in chat applications (`modules/aws/alerting`, #355) | Slack 워크스페이스 승인은 콘솔에서 사람이 1회. 리전 장애 때는 오지 않을 수 있다 → DR 판정은 GCP 경로 (#303) |
| DR 판정 알림 (GCP 경로) | Cloud Monitoring — Uptime Check(prod 주소 `/api/health`, 3개 지역), Cloud SQL·VPN 지표 | Cloud Monitoring 알림 정책 4개 (`envs/gcp-dr-standby/alerts.tf`, #303) | Slack `#point-alert` (Cloud Monitoring Slack 채널 — 봇 토큰 GitHub Secrets `DR_SLACK_BOT_TOKEN`) · 이메일 (GitHub Secrets `DR_ALERT_EMAILS`) · 콘솔 Monitoring → Alerting | P1: 외부 접속 실패(2개 이상 지역 동시, 60초 주기 — 약 1~2분) · 복제 멈춤(point DB commit 2분 정지) / P2: VPN 터널 전부 끊김 · Cloud SQL 디스크 80%. AWS 를 거치지 않는다 (ADR-0010) — 2026-12-11 KST 훈련에서 리전 장애 60분 동안 AWS 경로 알림 0건 |
| DR 상황판 (GCP) | Cloud Monitoring 기본 수집 지표 (Uptime Check · GKE Gateway · GKE · Cloud SQL) | Cloud Monitoring 대시보드 2개 (`envs/gcp-dr-standby`, #303) | 콘솔 Monitoring → Dashboards — "Point DR - 평시 상황판 (standby)" (`monitoring.tf`) · "Point DR - 운영 상황판 (전환 후)" (`dashboard-dr-ops.tf`) | 평시: 복제 신호·VPN·Cloud SQL / 전환 후(Z 순서): ① 외부 접속·열린 알림 → ② 응답 코드·p95 → ③ 파드 CPU·메모리·재시작·노드 → ④ Cloud SQL. 비율 지표는 PromQL 로 ×100 해 % 로 표시. 운영 상황판은 평시엔 GKE·Gateway 가 없어 일부 비어 있는 것이 정상 |
| Traces | — | — | — | 미구현 (선택: Tempo / X-Ray) |

- 배치: 모니터링 스택은 monitoring 노드 풀(On-Demand, ADR-0022)에 뜬다. dev 는 general 노드 (ADR-0028)
- GCP DR: 모니터링 스택을 두지 않는다 (Pilot Light). DR 중 확인은 Cloud Console 의 GKE·Cloud SQL 지표
  - DR 때 볼 로그(point 앱 컨테이너 · DR Cloud SQL · Cloud NAT 오류)는 Cloud Logging sink 로 GCS `point-platform-dr-obs-archive` 에도 모은다 — 60일 뒤 삭제, Failback 뒤 AWS S3 로 옮겨 장기 보관 (#448, `envs/gcp-dr-standby/dr-obs-archive.tf`)
  - S3 아카이브 `point-prod-dr-archive-<계정ID>` — Object Lock GOVERNANCE 365일(위변조 방지), 30일 뒤 Glacier Instant Retrieval(Athena 로 바로 조회 가능), 365일 뒤 삭제 (#448, `envs/aws-prod/20-data/dr-archive.tf`)
- p95 계산에 쓰는 히스토그램(`http_server_requests_seconds_bucket`)과 Tomcat 스레드 지표(`tomcat_threads_busy_threads`·`tomcat_threads_config_max_threads`)는 point-backend 4개 서비스의 `application.yml` 에서 켠다 (point-backend#63·#64). 환경 변수가 아니라 yml 이라 AWS·GCP(DR) 어디서 떠도 같은 지표가 나온다.

## 2. SLO

| SLI | SLO | 측정 |
|---|---|---|
| user-service·point-command·point-query 가용성 (서비스별) | 99.9% / 30일 | 5xx 제외 성공 요청 비율 (ALB) |
| point-query·user-service p95 지연 | < 300ms | `http_server_requests_seconds` |
| event p95 지연 (피크) | < 500ms | 동일 |
| 원장 반영 지연 | 99% 이벤트가 60초 내 반영 | Stream 의 가장 오래된 미처리 항목 나이 (`XPENDING` / consumer group lag, Stream ID 의 타임스탬프로 시간 환산) |
| DR 복제 Lag (= RPO) | p99 ≤ 5초 | `dr_heartbeat` 기반 (RDS pg_cron 이 1초마다 갱신) |

## 3. 대시보드

Grafana 대시보드는 `manifests/base/dashboards.yaml` 이 원본이다 (화면에서 고친 내용은 JSON 으로 옮겨야 남는다).

| 대시보드 | 상태 | 내용 |
|---|---|---|
| `Point / DEV Main` · `Point / PROD Main` (`point-main`, #241 · #339) | ✅ | 장애·이벤트 피크 때 먼저 여는 한 화면 — request 가 지나가는 순서로: 알람(등급별 개수·목록), 입구(WAF 차단·ALB request·5xx), 서비스(request·응답 코드·p95/p99), 용량(파드 수·노드 수·대기 파드·Hikari·RDS·Redis), 보상 지급(대기·실패), 오류 로그 건수(Loki). 패널 구성은 monitoring README |
| `Point / 상세 (실험)` (`point-overview`, #413) | 🟡 | 보조 대시보드 시안 — 메인에서 본 이상의 원인을 request 순서로: 서비스·API(URI별) → 확장·노드 → 파드·JVM → DB 연결(커넥션 예산) → RDS → Redis·보상 → 입구(ALB·WAF) → 로그. 확정되면 `Point / DB` 와 합친다. 패널 구성은 monitoring README |
| `Point / DB` (`point-db`, #359) | ✅ | DB 원인 분석 — Hikari, RDS 부하·디스크, RDS 로그, 앱 DB 오류 로그 |
| Kubernetes 기본 대시보드 | ✅ | kube-prometheus-stack 차트 기본 (노드·파드·네임스페이스 자원) |
| Business — 이벤트 참여 RPS, 당첨/낙첨/중복 비율 | ❌ | 앱 지표 필요 |
| DR — 복제 Lag, Replication Slot 크기, VPN 터널, Cloud SQL 쓰기량 | ❌ | |
| Cost — 일별 비용 | ❌ | Cost Explorer (finops.md) |

## 4. 알람

알람 규칙의 원본은 `manifests/base/rules.yaml`. 등급은 `severity` 라벨: critical = P1, warning = P2, info = P3. 괄호 안은 조건이 이어져야 하는 시간(`for`) — 비율·p95 는 2분 구간으로 계산한다 (#325). CloudWatch 알람 행은 알람 주기 기준

| 알람 | 조건 | 심각도 | 규칙 | 대응 |
|---|---|---|---|---|
| 서비스 다운 | 서비스 UP 파드 0 또는 수집 대상 없음 (1분) | P1 | ✅ `PointServiceUnavailable` | [incident-response](runbooks/incident-response.md) |
| 5xx 급증 | 서비스별 2분 동안 5xx ≥ 20건 (즉시) | P1 | ✅ `PointServiceErrorBurst` (#325) | [incident-response](runbooks/incident-response.md) |
| 5xx 비율 초과 | user-service·point-command·point-query 2분 5xx 비율 > 1% (1분) | P1 | ✅ `PointServiceErrorRateHigh` | [incident-response](runbooks/incident-response.md) |
| 지연 초과 | point-query·user-service 2분 p95 > 300ms (2분) | P2 | ✅ `PointServiceLatencyHigh` | 확장 상태(HPA·KEDA)·DB 커넥션 확인 |
| 이벤트 지연 초과 | event-service 2분 p95 > 500ms (1분) | P2 | ✅ `PointEventLatencyHigh` | KEDA 확장·Redis 확인 |
| 보상 지급 대기가 줄지 않음 | 대기(lag) + 처리 중(pending) > 1천 건이고 2분 동안 줄지 않음 (2분) | P2 | ✅ `PointRewardBacklogNotDraining` (#342) | point-command 확장(KEDA, #270)·DB 확인 |
| 보상 지급 대기 많음 | 대기(lag) + 처리 중(pending) > 1만 건 (2분) — 임시값, 부하 테스트 뒤 조정 | P2 | ✅ `PointRewardBacklogHigh` (#342) | point-command 확장(KEDA, #270) 확인 |
| DLQ(`reward:dlq`) 유입 | > 0 (즉시) | P3 | ✅ `PointRewardDlqNotEmpty` | 원인 분석 후 재처리 |
| Pending 파드 | point 파드 2분 이상 Pending | P2 | ✅ `PointPodPendingLong` | Karpenter 용량(Spot)·서브넷 IP 확인 |
| 컨테이너 OOMKilled | point 컨테이너가 메모리 limit 초과로 재시작 (즉시) | P2 | ✅ `PointContainerOOMKilled` (#325) | 메모리 limit·heap 설정 확인 |
| ALB 5xx 급증 | ALB 가 만든 5xx + 앱 5xx 2분 동안 20건 이상 — ALB 502·503·504 는 앱 지표에 없다 | P1 | ✅ CloudWatch `point-prod-alb-5xx-burst` (#404) | ALB 5xx 면 대상(파드)·타임아웃, 앱 5xx 면 [incident-response](runbooks/incident-response.md) |
| ALB 4xx 다량 | ALB 4xx + 앱 4xx 분당 100건 이상 2분 연속 | P2 | ✅ CloudWatch `point-prod-alb-4xx-surge` (#404) | WAF 로그 `aws-waf-logs-point-prod` 에서 IP·경로 확인 → 스캔이면 WAF 규칙 BLOCK 검토 |
| 스캔 경로 요청 | WAF `scanner-path-probe` 5분 동안 20건 이상 (`/.env`·`/wp-admin` 등 — web 이 200 을 줘도 잡힌다) | P3 | ✅ CloudWatch `point-prod-waf-scanner-path` (#404) | WAF 로그 라벨 `point:scanner-path` 로 IP 확인 |
| IP 당 요청 한도 초과 | WAF `rate-limit-per-ip` 매칭 5분 동안 1건 이상 = IP 하나가 5분에 2,000건 초과 (COUNT·BLOCK 모두 — 부하 테스트에도 울린다) | P2 | ✅ CloudWatch `point-prod-waf-rate-limit` (#535) | WAF 로그에서 `rate-limit-per-ip` 로 IP 확인 → 경로가 몇 개뿐·도구 UA·데이터센터 IP 면 매크로 → 차단 검토, 부하 테스트·공유 IP 면 무시 |
| 트래픽 급증 | ALB 요청 초당 500 이상 (1분 평균) — 이벤트 피크·부하 테스트에도 울린다 | P3 | ✅ CloudWatch `point-prod-alb-traffic-surge` (#404) | 이벤트·부하 테스트가 아니면 확장(파드·노드)·WAF 확인 |
| Route 53 Health Check 실패 | 3회 연속 | P1 | ❌ | DR 판단 절차 진입 |
| 복제 Lag 초과 | > 30초 (5분) | P1 | ❌ | RPO 위반 위험 → 구독 상태(`pg_stat_subscription`)·VPN 점검 |
| Replication Slot 비대 | > 10GB (`max_slot_wal_keep_size` 의 50%, 5분) | P2 | ✅ CloudWatch `point-prod-rds-replication-slot-lag` (#140) | 구독 정지 여부 확인. 상한을 넘으면 slot 이 무효화돼 재동기화 필요 |
| RDS 디스크 부족 | 남은 디스크 < 5GB (5분) | P1 | ✅ CloudWatch `point-prod-rds-free-storage-low` (#140) | 자동 확장 상한(`max_allocated_storage`)·slot 비대·로그 확인 |
| RDS CPU | > 80% (10분) | P2 | ✅ CloudWatch `point-prod-rds-cpu-high` (#140) | 느린 쿼리 로그(#194)·이벤트 부하 확인 |
| RDS 접속 수 | > max_connections 의 약 80% (10분) | P2 | ✅ CloudWatch `point-prod-rds-connections-high` (#140) | 파드 수 × Hikari 풀 크기 확인 |
| AWS Backup 작업 실패 | `point-prod-backup-vault` 백업 작업 FAILED·ABORTED·EXPIRED (이벤트, 약 5분 내) | P2 | ✅ EventBridge `point-prod-backup-job-failed` (#419) | 작업의 `statusMessage` 확인 → 다음 02:00 KST 일간 백업 성공 여부 확인. PITR(7일)은 별개라 바로 복구 불가 상황은 아님 |
| VPN 터널 Down | 1개 Down | P3 / 전부 Down P1 | ❌ | |
| ElastiCache 메모리 | 노드별 > 75% (10분) | P2 | ✅ CloudWatch `point-prod-redis-00N-memory-high` (#415) | Stream 보존(`XTRIM MINID`) 동작·이벤트 규모 확인. 가득 차면 판정·기록이 모두 막힌다 |
| ElastiCache eviction | 노드별 5분 동안 1건 이상 — 정상이면 0 | P2 | ✅ CloudWatch `point-prod-redis-00N-evictions` (#415) | 메모리 한도 도달. 판정용 TTL 키가 지워졌을 수 있어 이벤트 판정 결과 확인 + 메모리 알람과 같은 대응 |
| ElastiCache CPU | 노드별 > 45% (15분) — vCPU 2개 노드 AWS 권장값 90 / vCPU 수 | P2 | ✅ CloudWatch `point-prod-redis-00N-cpu-high` (#415) | 이벤트 부하·느린 명령(`SLOWLOG`) 확인, 지속되면 노드 타입 상향 검토 |
| 예산 | 월 예산 80% | P3 | ❌ | FinOps 점검 |

- ALB 알람(#404)의 요청 수·4xx·5xx 기준은 같은 ALB 뒤에 Grafana·ArgoCD 가 있던 때(#357, #206 이전) 여유 있게 잡았다 — 지금은 관리 UI 가 ALB 에 없다. 기준값은 `infra/terraform/global/aws/waf/locals.tf`
- ❌ 는 아직 규칙이 없다. AWS 서비스 이벤트(Backup 등)는 EventBridge 규칙 → 같은 SNS 토픽 (#419). CloudWatch 지표 알람은 CloudWatch Alarm(Terraform) → SNS `point-<env>-alerts` → Slack 으로 만든다 (#140·#355). prod 만, dev 는 끔
- dev 는 Alertmanager 가 없어 알림 상태 관리가 없다. 발생 중 알람은 Grafana `ALERTS` 지표로 dev 에서도 보인다

## 5. 로그 장기 보관·조회 — S3 + Athena (goal #457)

AWS 로그는 S3 에 장기 보관하고 Athena(SQL)로 조회한다. Grafana·CloudWatch 는 최근 로그(보관 7~30일), 그보다 오래된 로그·감사 조사는 Athena.

| 보관 위치 | 로그 | 보관 |
|---|---|---|
| 로그 아카이브 `point-<env>-log-archive-<계정ID>` (`modules/aws/log-archive`, #458) | VPC Flow Logs·DNS 쿼리 로그(#459), CloudTrail 쓰기 관리 이벤트(prod 만, #460), `cwlogs/`(RDS·WAF·EKS) | Object Lock GOVERNANCE (위변조 방지) — prod 365일(30일 뒤 Glacier Instant Retrieval), dev 1일·30일 뒤 삭제 |
| ALB 로그 `point-platform-<env>-alb-logs` (#461) | ALB 접근 로그 | Object Lock 없음 — prod 365일(30일 뒤 Glacier IR), dev 30일 |

**조회:** Athena 콘솔 → 워크그룹 `point-<env>-logs` → 데이터베이스 `point_<env>_logs` (`modules/aws/log-athena`, #465). DR 기간 GCP 로그는 prod 의 별도 워크그룹 `point-prod-dr-archive` (dr-runbook 5-1).

| 테이블 | 로그 | 파티션 (WHERE 에 꼭 넣는다) |
|---|---|---|
| `vpc_flow_logs` | VPC Flow Logs (Parquet) | `year`·`month`·`day`·`hour` (문자열, `'2026'`·`'12'`·`'11'`·`'08'`) |
| `dns_query_logs` | Route 53 Resolver 쿼리 로그 | `dt` (`'2026/12/11'`) |
| `alb_access_logs` | ALB 접근 로그 | `dt` |
| `cwlogs` | RDS·WAF·EKS (`source` = `rds`·`waf`·`eks`) | `source`, `dt` |
| `cloudtrail` | CloudTrail (prod 만) | `region` (`ap-northeast-2`, 전역 서비스 IAM 등은 `us-east-1`), `dt` |

- **날짜 파티션은 UTC 다.** KST 오전 9시 이전 사건은 전날 `dt` 에 있다 → 하루를 볼 때는 `dt IN ('전날', '당일')` 처럼 두 날을 넣는다
- 쿼리 한 번에 10GB 까지만 스캔한다 (워크그룹 한도). 파티션 조건을 빼면 한도에 걸려 실패한다 — 서울 약 $5/TB
- 결과 파일은 워크그룹 결과 버킷에 30일 뒤 삭제 (로그 원문이 들어 있다)

```sql
-- ALB: 특정 날 5xx 응답 경로 상위 (UTC 날짜)
SELECT request_url, elb_status_code, count(*) AS n
FROM alb_access_logs
WHERE dt = '2026/12/11' AND elb_status_code >= 500
GROUP BY 1, 2 ORDER BY n DESC LIMIT 20;

-- RDS·WAF·EKS: 로그 줄 풀어 보기 (logevents 를 UNNEST, CONTROL_MESSAGE 는 제외)
SELECT from_unixtime(e.timestamp / 1000) AT TIME ZONE 'Asia/Seoul' AS kst, loggroup, e.message
FROM cwlogs CROSS JOIN UNNEST(logevents) AS t(e)
WHERE source = 'rds' AND dt = '2026/12/11' AND messagetype = 'DATA_MESSAGE'
  AND e.message LIKE '%ERROR%'
ORDER BY kst DESC LIMIT 100;

-- CloudTrail: 누가 무엇을 바꿨나 (쓰기 이벤트만 쌓인다)
SELECT eventtime, useridentity.arn, eventsource, eventname, sourceipaddress, errorcode
FROM cloudtrail
WHERE region = 'ap-northeast-2' AND dt = '2026/12/11'
  AND eventsource = 'ec2.amazonaws.com'
ORDER BY eventtime DESC LIMIT 50;

-- VPC Flow Logs: 거부된 트래픽 상위 출발지 (한 시간)
SELECT srcaddr, dstport, count(*) AS n
FROM vpc_flow_logs
WHERE year = '2026' AND month = '12' AND day = '11' AND hour = '08' AND action = 'REJECT'
GROUP BY 1, 2 ORDER BY n DESC LIMIT 20;

-- DNS: 특정 도메인을 조회한 출발지
SELECT query_timestamp, srcaddr, query_name, rcode
FROM dns_query_logs
WHERE dt = '2026/12/11' AND query_name LIKE '%amazonaws.com.'
LIMIT 50;
```
