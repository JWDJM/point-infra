# 모니터링 스택 (ADR-0026, observability.md)

지표는 Prometheus, 로그는 Alloy → Loki(S3), 화면은 Grafana, 알람은 Alertmanager. 모두 monitoring 노드 풀(ADR-0022, On-Demand)에 뜬다 (Alloy·node-exporter 는 모든 노드).

- aws-dev 는 최소 사양(#152): Alertmanager 없음, Prometheus 보존 12h·requests 축소 (`kube-prometheus-stack/values-aws-dev.yaml`). 알람 확인은 prod.
- aws-dev 에는 monitoring 노드 풀이 없다 (ADR-0028) → 스택 전체가 general 노드에 뜬다. 배치는 각 `values-aws-dev.yaml` 의 nodeSelector, Loki 는 `envs/aws-dev/30-cluster` 의 `loki_extra_helm_parameters`.

```text
 앱 /actuator/prometheus ◀── PodMonitor ── Prometheus ──▶ Grafana
 node-exporter, kube-state-metrics, redis-exporter ◀──┘   └─▶ 규칙 ──▶ Alertmanager
 파드 로그 ──▶ Alloy (노드마다) ──▶ Loki ──▶ S3 ──────────▶ Grafana
 CloudWatch (RDS, ElastiCache, ALB) ─────────────────────▶ Grafana (조회만)
```

## 누가 무엇을 만드나

| 무엇 | 어디서 | 설치 |
|---|---|---|
| kube-prometheus-stack, Alloy, redis-exporter | `kube-prometheus-stack/`, `alloy/`, `redis-exporter/` values | ArgoCD (`k8s/argocd/aws-<env>/apps.yaml`) |
| PodMonitor, 기록·알람 규칙, 대시보드, redis-exporter 주소(ExternalSecret) | `manifests/base` + `manifests/overlays/aws-<env>` | ArgoCD `monitoring-manifests` |
| Loki | `loki/values.yaml` | ArgoCD Application 을 **Terraform** 이 만든다 (버킷 이름에 계정 ID — #100 과 같은 이유) |
| Loki S3 버킷, Loki·Grafana Pod Identity | Terraform | `modules/aws/loki-storage`, `modules/aws/observability` |

## 서비스계정 이름 계약 (Terraform Pod Identity 와 같아야 한다)

| 네임스페이스 / 서비스계정 | 권한 | values |
|---|---|---|
| `monitoring/loki` | Loki 버킷 읽기·쓰기 | `loki/values.yaml` `serviceAccount.name` |
| `monitoring/grafana` | CloudWatch 읽기 | `kube-prometheus-stack/values.yaml` `grafana.serviceAccount.name` |

## 앱 쪽 전제 (이 폴더 밖)

- 앱 지표는 PodMonitor 가 파드 라벨 `app` + 컨테이너 포트 번호로 찾는다 → 앱 매니페스트 변경 없음.
- **p95** 는 앱이 `http.server.requests` 히스토그램(`_bucket`)을 내보내야 계산된다. point-backend 각 서비스 `application.yml` 에서 켠다 (point-backend#63). 이 설정이 든 이미지가 배포되기 전에는 p95 패널·지연 알람이 비어 있다.
- **Tomcat 스레드 지표**(`tomcat_threads_busy_threads`·`tomcat_threads_config_max_threads`, 요청 스레드 포화 확인용)도 같은 곳에서 켠다 (point-backend#64).
- 로그의 `level`·`traceId` 는 앱 로그가 JSON(`LOGGING_STRUCTURED_FORMAT_CONSOLE=logstash`) 일 때만 나온다.

## 화면 접속

Grafana·Prometheus·Alertmanager 는 **ALB 에 노출하지 않는다** — 환경별 작업 서버에서 port-forward 로만 연다 (#206. 예전 ALB 경로 `/grafana` 는 #139 에서 열었다가 #206 에서 없앴다). 노트북 브라우저로 보려면 노트북 → 작업 서버 SSM 포트 포워딩을 한 번 더 연다 — 절차는 `docs/04-infrastructure/terraform-guide.md` "관리 UI 접속".
로그인 정보는 Secrets Manager `point-<env>/grafana` (`admin-user`, `admin-password`) — 팀이 공유하는 고정 값이라 merge·재시작해도 바뀌지 않는다 (#210).

- 주소는 dev·prod 모두 `http://localhost:3000/grafana/` — 로컬 포트 **3000** 을 쓴다 (`root_url` 이 이 주소라 다른 포트로 열면 로그인 뒤 3000 으로 이동한다)
- sub-path 설정(`serve_from_sub_path`, `root_url`)은 `kube-prometheus-stack/values*.yaml`
- Slack 알람의 제목 링크(`title_link`)도 `localhost:3000` — port-forward 를 연 상태에서만 열린다
- 비밀번호 흐름: Secrets Manager → ExternalSecret `grafana-admin`(`manifests/base/grafana-admin-secret.yaml`) → `grafana.admin.existingSecret`. 값은 사람이 `put-secret-value` 로 넣는다 (AGENTS §4.1 ③). 바꾼 뒤에는 ExternalSecret 반영(최대 1h, force-sync 가능) 후 Grafana 파드를 재시작해야 적용된다

port-forward (작업 서버 안에서 실행):

```bash
kubectl -n monitoring port-forward svc/grafana 3000:80          # http://localhost:3000/grafana/ (sub-path)
kubectl -n monitoring port-forward svc/kps-prometheus 9090:9090
kubectl -n monitoring port-forward svc/kps-alertmanager 9093:9093   # prod 만 (dev 는 Alertmanager 없음)
kubectl -n monitoring port-forward ds/alloy 12345:12345
```

## 대시보드를 고칠 때

화면에서 고친 내용은 Grafana 파드가 다시 뜨면 사라진다 → **Share → Export → JSON** 을 `manifests/base/dashboards.yaml` 에 붙여 넣는다.

## 메인 대시보드 (`Point / DEV Main` · `Point / PROD Main`, #241 · #339)

장애·이벤트 피크 때 먼저 여는 한 화면. request 가 지나가는 순서(WAF → ALB → 앱 → DB·Redis → 보상 지급)로 위에서 아래로 본다. 원인 분석은 위쪽 **Point 상세**(`Point / 상세 (실험)` · `Point / DB`)·**Kubernetes** 링크로 넘어간다.

| 줄 | 타일 | 출처 |
|---|---|---|
| ① 알람 | 주요 알람 개수(P1 긴급 / P2 주의 / P3 참고), 알람 목록(등급 · 알람 · 설명 · 네임스페이스 · 서비스 · 파드 · 시작, #316) | Prometheus `ALERTS` |
| ② 입구 (WAF · ALB) | 차단된 request(WAF) — 규칙별 차단 · COUNT 통과, ALB request · 5xx — 들어온 request · ALB 가 만든 5xx · 앱이 만든 5xx (request·앱 5xx 는 앱 대상만, #357) | CloudWatch (1분 합계, 몇 분 늦음) |
| ③ 서비스 | 서비스별 request(쌓아 그림 — 맨 위 선 = 전체), 응답 코드별 request(2xx · 4xx · 5xx), 서비스별 응답 시간(p95 · p99) | 앱 지표 |
| ④ 용량 | 파드 수(현재 / 최대), 노드 수(노드 풀별) · 대기 파드(#357), DB 커넥션 풀(Hikari), RDS CPU, Redis 메모리 | kube-state-metrics, 앱 지표, CloudWatch, redis-exporter |
| ⑤ 보상 지급 | 보상 지급 대기(대기 = lag, 처리 중 = pending — 1천 주황 · 1만 빨강), 보상 지급 실패(DLQ) | redis-exporter |
| ⑥ 오류 로그 | `Connection is not available`, `reward apply failed`, `reward stream read failed`, `moved to DLQ` 1분당 건수 — 세부 대시보드(#307)가 머지되면 그쪽으로 옮긴다 | Loki 문자열 검색 |

- **제목** 은 환경마다 다르다. 대시보드 정의는 `manifests/base/dashboards.yaml` 하나이고, `manifests/overlays/aws-<env>` 의 `replacements` 가 제목만 바꾼다 (`dashboard-env.yaml` 의 `mainTitle`). uid 는 `point-main` 그대로라 링크는 같다. base 의 `point-main.json` 은 `uid` → `title` 순서로 시작해야 한다.
- **위쪽 변수**: `서비스`(응답 코드별 request), `WAF`·`ALB`·`RDS`(CloudWatch 타일 — `ALB` 는 ALB 5xx 에만 적용). dev·prod 가 같은 AWS 계정이라 WAF·ALB·RDS 는 두 환경 것이 모두 보인다 → 볼 것을 고른다.
- **입구 줄** 은 앱에 닿기 전에 막힌 request 를 본다. WAF 차단(403)과 ALB 가 만든 5xx(502·503·504)는 앱 지표에 찍히지 않는다. ALB request 는 많은데 서비스별 request 가 적으면 그 사이에서 빠진 것이다.
- **ALB 타일의 들어온 request·앱 5xx 는 앱 대상만 센다** (#357). 같은 ALB 뒤에 Grafana(`/grafana`)·ArgoCD(`/argocd`)도 있던 때(#206 이전), ALB 전체로 세면 대시보드를 보는 것만으로 request 가 분당 수백 개 늘고 Grafana 자체 501(`/apis/*`)이 "앱 5xx" 로 잡혔다. 대상 그룹 이름은 LBC 가 `k8s-<HTTPRoute 네임스페이스 8자>-<HTTPRoute 이름 8자>-<해시>` 로 만든다 → CloudWatch `SEARCH` 의 `TargetGroup=point` 로 point 네임스페이스 대상만 고른다 (Grafana 는 `k8s-monitori-…`, ArgoCD 는 `k8s-argocd-…`). 앱 HTTPRoute 를 다른 네임스페이스로 옮기면 이 조건도 바꾼다
- **노드 수 · 대기 파드**: 대기 파드(`kube_pod_status_unschedulable`) = 들어갈 노드가 없어 스케줄되지 못한 파드. Karpenter 는 이 파드가 생길 때만 노드를 늘린다. 이미지 받는 중(ContainerCreating)인 Pending 은 포함하지 않는다
- **응답 코드별 request** 로 4xx 를 본다 (로그인 안 함·잘못된 값·이벤트 종료 등). 5xx 비율은 알람(`PointServiceErrorRateHigh`·`PointServiceErrorBurst`)이 판단한다.
- **주요 알람 개수·알람 목록** 은 Prometheus 의 `ALERTS` 지표라 Alertmanager 가 없는 dev 에서도 나온다. 타일은 등급별 개수, 옆의 표는 이름·대상·시작 시각
  - 등급은 알람 규칙의 `severity` 라벨: critical = **P1 긴급**(서비스 다운·5xx 급증·5xx 1% 초과, 즉시 대응), warning = **P2 주의**(응답 지연·보상 적체·Pending·OOM), info = **P3 참고**(DLQ 유입)
  - 표의 설명 칸은 `rules.yaml` 알람 10개와 자주 울리는 차트 기본 알람만 한글이다 (패널의 값 매핑). **알람을 추가·이름 변경하면 매핑도 같이 고친다.** 나머지는 Alerting → Alert rules 에서 본다
  - 시작 칸은 `ALERTS_FOR_STATE`(조건이 처음 맞은 시각). `for` 가 없는 알람은 `-`
  - 서비스 다운·재시작·OOM 은 타일을 따로 두지 않는다 — 알람(`PointServiceUnavailable`·`PointContainerOOMKilled`·기본 알람)이 목록에 뜬다
- **응답 시간** 은 p95(기록 규칙 `job:http_server_requests:p95_5m`, SLO 기준 5분). 지연 알람은 더 빨리 잡으려고 2분 기준(`p95_2m`)을 쓴다 — 아래 알람 규칙. p99 는 점선. 주황 선 300ms · 빨강 선 500ms. 히스토그램이 든 앱 이미지(point-backend#63) 이전 시간대는 비어 있다.
- **파드 수** 는 HPA·KEDA 가 있는 서비스가 나온다.
- **보상 지급 대기** 의 "대기" 는 redis-exporter 의 `redis_stream_group_lag` 다 (아직 꺼내지 않은 건수). 알람도 같은 값(대기 + 처리 중, 기록 규칙 `point:reward_backlog`)과 같은 기준(1천 · 1만)을 쓴다 (#342).
- **Redis 최대치 선** 은 exporter 가 `maxmemory` 를 읽을 수 있을 때만 그려진다 (ElastiCache 는 `CONFIG` 명령 제한).
- 파드 CPU·노드 수·Pending 파드는 메인에서 뺐다 → `Point / 상세 (실험)` ② · ③ 줄과 Kubernetes 기본 대시보드에서 본다.

## DB 세부 대시보드 (`Point / DB`, #359)

메인의 **DB 커넥션 풀 · RDS CPU** 가 이상할 때 연다 (메인 위쪽 **Point 상세** 링크). 위에서부터 읽으면 원인이 좁혀진다.

| 줄 | 패널 | 데이터 | 이렇게 읽는다 |
|---|---|---|---|
| ① 앱 → DB 연결 | 커넥션 사용 중·유휴(풀 최대 선), 대기 요청, 획득 시간, 사용 시간, 획득 timeout | 앱 지표 `hikaricp_*` (30초) | 대기 > 0 = 풀 부족. 사용 시간 ↑ = 쿼리·트랜잭션이 길다. timeout = 사용자가 오류를 받음 |
| ② RDS 부하 | CPU(80% 선), **CPU 크레딧**, DB 커넥션 수, 여유 메모리, 스왑 | CloudWatch `AWS/RDS` (1분 단위, 몇 분 늦음) | t4g 는 크레딧이 0 이면 CPU 가 기본 성능으로 묶인다 |
| ③ RDS 디스크 | 읽기·쓰기 IOPS, 지연, 디스크 대기열(1 선), 처리량, 여유 스토리지 | 같음 | 대기열이 계속 1 이상 = 디스크 병목 |
| ④ RDS 로그 | 종류별 건수(느린 쿼리·락 대기·데드락·FATAL·ERROR), 느린 쿼리·락·데드락 목록, FATAL·ERROR 목록 | CloudWatch Logs `/aws/rds/instance/<DB>/postgresql` (#194) | 데드락은 0 이어야 한다. 바인드 값은 남지 않는다 (쿼리 모양만) |
| ⑤ 앱 로그 | DB 오류 종류별 건수(커넥션 획득 실패·락/쿼리 timeout·중복 키·그 밖의 PSQLException), 원문, db-migration Job 로그 | Loki 문자열 검색 | 중복 키는 멱등 처리로 막힌 것 — 소량은 정상 |

- 위쪽 변수: `서비스`(①⑤, DB 를 쓰는 서비스만), `RDS`(②③, 여러 개), `RDS 로그`(④, 하나만). dev·prod 가 같은 AWS 계정이라 RDS 는 두 환경 것이 모두 보인다 → `point-<env>-pg` 를 고른다
- 넣지 않은 것: DR 복제(slot lag · WAL, 논리 복제 연결 후), Top SQL(Performance Insights 필요), 테이블·인덱스 통계(postgres_exporter 필요), EBS 버스트 잔량(`EBSIOBalance%` · `EBSByteBalance%`, 수집 확인 후)

## 상세 대시보드 — 실험 (`Point / 상세 (실험)`, uid `point-overview`, #413)

"메인 1개 + 보조 1개" 의 보조 대시보드 시안. 메인에서 이상을 본 뒤 원인을 끝까지 따라간다. 지우기로 한 `Point / 서비스 개요` 자리(uid `point-overview`)에서 먼저 써 보고, 확정되면 `Point / DB` 와 합친다 (그때까지 `Point / DB` 는 그대로).

request 가 지나가는 순서로 줄을 놓았다. **①④ 만 펼쳐 두고 나머지는 접혀 있다** — 접힌 줄은 펼칠 때만 조회한다 (화면 부담 · CloudWatch 조회 비용 감소).

| 줄 | 패널 | 데이터 |
|---|---|---|
| ① 서비스 · API | 서비스별 요청 · 5xx 비율 · p95, `$service` URI별 요청 · p95 · 4xx/5xx(URI · 상태코드별) | 앱 지표, 기록 규칙 `_5m` (메인과 같은 값) |
| ② 확장 · 노드 | 레플리카 현재 · 목표 · 최대 · 최소(HPA · KEDA), 준비됨 · 준비 안 됨 파드, 노드 수(노드 풀 · On-Demand/Spot), 대기 파드, **Alloy 메모리**(개요에서 옮김) | kube-state-metrics, cAdvisor |
| ③ 파드 · JVM | 파드별 CPU(requests 점선) · CPU 사용률(requests 대비, 60% · 70% 선 = 확장 기준) · 메모리(limit 점선), 재시작(1시간), 마지막 종료 원인, heap · GC 멈춤 비율 · Tomcat 요청 처리 스레드 | cAdvisor, kube-state-metrics, 앱 지표 |
| ④ DB 연결 | `Point / DB` ① Hikari 패널(DB 를 쓰는 서비스 전체, `서비스` 변수와 무관) + **커넥션 예산**(앱 풀 최대 합계 · 앱 풀 연결 · RDS 실제 연결 · prod 연결 알람 330 선) | 앱 지표 + CloudWatch (Mixed) |
| ⑤ RDS 부하 · 디스크 | `Point / DB` ②③ + **CPU 크레딧 초과 과금**(`CPUSurplusCreditsCharged`, #408) | CloudWatch `AWS/RDS` |
| ⑥ Redis · 보상 지급 | ElastiCache 엔진 CPU · 메모리 사용률 · 연결 · Evictions, Redis 명령별 처리 · 평균 처리 시간, 클라이언트 연결, 보상 Stream 대기(lag) · 처리 중(consumer별), DLQ | CloudWatch `AWS/ElastiCache`, redis-exporter |
| ⑦ 입구 | ALB 응답 시간 p95 · p99, 비정상 대상(앱 대상 그룹) · 연결 거부, WAF 규칙별 차단 · 한도 초과 | CloudWatch `AWS/ApplicationELB` · `AWS/WAFV2` |
| ⑧ 로그 | `$service` WARN · ERROR · Exception 원문, `Point / DB` ④⑤ (RDS 로그 · 앱 DB 오류 로그 · db-migration) | Loki, CloudWatch Logs |

- 위쪽 변수: `서비스`(하나), `파드`, `RDS`(④⑤), `RDS 로그`(⑧, 하나만), `Redis`(⑥, 노드 `point-<env>-redis-00N`), `WAF` · `ALB`(⑦). dev · prod 가 같은 AWS 계정이라 CloudWatch 변수는 두 환경 것이 모두 보인다 → 볼 것을 고른다
- **커넥션 예산**: 확장으로 파드가 늘면 앱 풀 최대 합계가 오른다. 이 값이 RDS `max_connections`(인스턴스 크기로 정해짐 — 파라미터 그룹에서 확인)에 가까워지면 새 파드가 DB 에 붙지 못한다. 부하 테스트 때 먼저 본다
- **ALB 응답 시간 · 연결 거부** 는 ALB 전체라 같은 ALB 의 Grafana · ArgoCD 요청도 섞인다. 비정상 대상은 `SEARCH` 의 `TargetGroup=point` 로 앱 대상만 센다 (메인 ALB 타일과 같은 이유)
- **⑥ Redis 명령별** 은 exporter 가 `INFO commandstats` 를 읽을 수 있을 때만 나온다. `evalsha` = Lua 판정, `xadd` = 보상 기록, `xreadgroup` · `xack` = 보상 반영
- ④ 는 `서비스` 변수를 따르지 않는다 — 변수 기본값이 DB 를 쓰지 않는 event-service 라 ④ 가 비어 보였다. 범례로 서비스를 구분한다
- **CPU throttling 패널은 두지 않는다** — 앱 컨테이너에 CPU limit 이 없어(burst 허용) throttling 지표가 생기지 않는다. 대신 확장 기준과 같은 requests 대비 사용률을 본다
- 아직 없는 것 (수집 설정 필요, 별도 이슈): KEDA 스케일러 값 · Karpenter 노드 생성 시간 · Spot 중단, EBS 버스트 잔량, K8s 이벤트(OOMKilled · FailedScheduling · Evicted)

## 알람 받기 — Slack (#200, prod 만)

Prometheus 알람은 **Alertmanager → Slack Incoming Webhook** 으로 `#point-alert` 에 온다. CloudWatch 알람(RDS·ALB·WAF·Redis·Backup)은 SNS → Amazon Q 로 같은 채널에 오지만 경로가 따로다 (`modules/aws/alerting`). dev 는 Alertmanager 가 없어 받지 않는다.

| 무엇 | 어디 |
|---|---|
| 경로·수신처·메시지 모양 | `kube-prometheus-stack/values-aws-prod.yaml` 의 `alertmanager.config` · `templateFiles` |
| 웹훅 URL | Secrets Manager `point-prod/alertmanager` (`slack-webhook-url`) → ExternalSecret `alertmanager-slack`(`manifests/overlays/aws-prod`) → `/etc/alertmanager/secrets/alertmanager-slack/` |
| 나가는 길 | DNS Firewall 허용 목록에 `hooks.slack.com` (`modules/aws/vpc/dns_firewall.tf`) |

| 등급 | 보내는 것 | 다시 알림 |
|---|---|---|
| P1 critical | 전부 (Point 알람 + 차트 기본 알람) | 1시간 |
| P2 warning | 전부 | 4시간 |
| P3 info | `Point*` 알람만 (DLQ) — 차트 기본 info 알람은 양이 많아 버린다 | 12시간 |
| — | `Watchdog`·`InfoInhibitor` 는 보내지 않는다 | — |

- 묶음: `alertname` + `namespace` 로 묶어 30초 기다린 뒤 1개 메시지로 보낸다. 해결(resolved)도 보낸다 (초록)
- 시각은 KST 로 찍는다 (UTC + 9시간 — Alertmanager 이미지에 tzdata 가 없을 수 있어 `tz` 함수를 쓰지 않는다)
- **처음 켤 때 순서**: ① Slack 앱에서 `#point-alert` Incoming Webhook 만들기 → ② 사람이 `point-prod/alertmanager` 에 `{"slack-webhook-url":"..."}` 를 `put-secret-value` (AGENTS §4.1 ③, URL 은 명령줄·셸 기록에 남기지 않는다) → ③ 머지. **Secret 이 없으면 Alertmanager 파드가 볼륨을 기다리며 뜨지 않는다** — 값을 먼저 넣는다
- 수신 확인: 머지 뒤 Grafana 메인 ① 알람 목록에 떠 있는 P1·P2 알람이 몇 분 안에 Slack 에 오는지 본다 (Alertmanager 화면 port-forward 9093 에서도 같은 목록). 울리는 알람이 없으면 웹훅 자체는 Slack 앱의 Incoming Webhook 화면 예시처럼 개인 PC 에서 `curl -X POST -H 'Content-type: application/json' --data '{"text":"test"}' <URL>` 로 확인한다. 클러스터 Alertmanager 에 시험 알람을 직접 넣는 것(`amtool alert add`)은 AGENTS §4.1 표에 없는 작업이라 하지 않는다
- **다중화 (#449)**: prod Alertmanager 는 2개(`alertmanager-kps-0`·`-1`)다. 둘이 클러스터로 묶여 같은 알림은 한 번만 보내고, 한 파드가 내려가도 다른 파드가 보낸다. PDB(minAvailable 1)로 노드 교체 때 둘이 같이 내려가지 않고, 가능하면 다른 AZ 에 뜬다(soft). **Prometheus 는 1개** — Prometheus 파드가 내려가 있는 동안에는 알람 판단 자체가 멈춘다
- 알람이 너무 많으면 규칙을 끄지 말고 경로(`routes`)나 `repeat_interval` 을 조정한다. 특정 알람만 잠시 멈추려면 Alertmanager silence

## 알람 규칙 (`manifests/base/rules.yaml`, #325)

수집·평가는 30초. 1건이 곧 문제인 것은 **즉시**(for 없음), 가끔 나올 수 있는 것은 **2분 기준 + 짧은 for** 로 확인한다. 등급은 `runbooks/incident-response.md` 1장 — P1 critical 즉시 대응 / P2 warning 확인 필요 / P3 info 원인 분석 후 처리.

| 등급 | 알람 | 조건 | for | 문제 시작 → 울림 (대략) |
|---|---|---|---|---|
| P1 | PointServiceErrorBurst | 서비스별 2분간 5xx ≥ 20건 | 즉시 | 1~1.5분 |
| P1 | PointServiceErrorRateHigh | 2분 5xx 비율 > 1% (user-service·point-command·point-query) | 1분 | 2~3분 |
| P1 | PointServiceUnavailable | UP 파드 0개 또는 수집 대상 없음 | 1분 | 1.5~2분 |
| P2 | PointServiceLatencyHigh | 2분 p95 > 300ms (point-query·user-service) | 2분 | 3~4분 |
| P2 | PointEventLatencyHigh | 2분 p95 > 500ms (event-service) | 1분 | 2~3분 |
| P2 | PointRewardBacklogNotDraining | 보상 지급 대기(lag + pending) > 1천 이고 2분 동안 줄지 않음 | 2분 | 4~5분 |
| P2 | PointRewardBacklogHigh | 보상 지급 대기(lag + pending) > 1만 | 2분 | 2.5~3분 |
| P2 | PointContainerOOMKilled | point 컨테이너 OOMKilled 재시작 | 즉시 | 1분 안팎 |
| P2 | PointPodPendingLong | point 파드 Pending | 2분 | 2.5~3분 |
| P3 | PointRewardDlqNotEmpty | DLQ ≥ 1 | 즉시 | 1분 안팎 |

- 비율·p95 알람은 2분 요청이 **초당 0.2건 이상**일 때만 판단한다 (`job:http_server_requests:rate_2m`) — 요청이 적으면 1건 실패·느린 요청 1개로 기준을 넘는다
- 2분인 이유: 수집이 30초라 1분 범위에는 데이터가 2개뿐 → 수집이 한 번만 빠져도 값이 비고 for 타이머가 처음부터 다시 시작된다
- 대시보드·SLO 는 5분 기준(`_5m`) 그대로 — 화면이 덜 출렁인다
- 5xx 급증 기준(20건/2분)·최소 요청 수(0.2 rps)는 prod 트래픽을 보고 조정한다
- 보상 적체는 pending 만이 아니라 **지급 대기 전체**(아직 꺼내지 않은 lag + 처리 중 pending, `point:reward_backlog`)로 본다 (#342). point-command 는 한 번에 100건씩 꺼내서 pending 은 파드당 100건 안팎에 머문다 — 느릴 때 쌓이는 곳은 lag 다. 1만 건은 임시값: 부하 테스트(#17)에서 초당 처리량을 재고 "60초 안에 비울 수 있는 양"으로 조정한다
