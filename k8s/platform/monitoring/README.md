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

Grafana 는 앱 Gateway(ALB)의 `/grafana` 경로로 연다 (#139). 로그인 정보는 Secrets Manager `point-<env>/grafana` (`admin-user`, `admin-password`) — 팀이 공유하는 고정 값이라 merge·재시작해도 바뀌지 않는다 (#210).

| 환경 | 주소 |
|---|---|
| dev | `https://dev.alliwant.store/grafana/` |
| prod | `https://alliwant.store/grafana/` |

- ALB 80·443 은 sg-alb 허용 CIDR 에서만 열린다 (network-design §4). 관리 UI 팀 IP 제한은 #206
- sub-path 설정(`serve_from_sub_path`, `root_url`)은 `kube-prometheus-stack/values*.yaml`, 경로 규칙은 `manifests/base/grafana-route.yaml`
- 비밀번호 흐름: Secrets Manager → ExternalSecret `grafana-admin`(`manifests/base/grafana-admin-secret.yaml`) → `grafana.admin.existingSecret`. 값은 사람이 `put-secret-value` 로 넣는다 (AGENTS §4.1 ③). 바꾼 뒤에는 ExternalSecret 반영(최대 1h, force-sync 가능) 후 Grafana 파드를 재시작해야 적용된다

port-forward (ALB 를 쓸 수 없을 때, 그리고 Prometheus·Alertmanager·Alloy):

```bash
kubectl -n monitoring port-forward svc/grafana 3000:80          # http://localhost:3000/grafana/ (sub-path)
kubectl -n monitoring port-forward svc/kps-prometheus 9090:9090
kubectl -n monitoring port-forward svc/kps-alertmanager 9093:9093   # prod 만 (dev 는 Alertmanager 없음)
kubectl -n monitoring port-forward ds/alloy 12345:12345
```

## 대시보드를 고칠 때

화면에서 고친 내용은 Grafana 파드가 다시 뜨면 사라진다 → **Share → Export → JSON** 을 `manifests/base/dashboards.yaml` 에 붙여 넣는다.

## 메인 대시보드 (`Point / 메인`, #241)

장애·이벤트 피크 때 먼저 여는 한 화면. 위에서 아래로 "이상이 있나 → 언제부터·어느 서비스 → 자원 한계 → 오류 로그" 순서로 본다. 원인 분석은 위쪽 **Point 상세**(아래 세부 대시보드 3개)·**Kubernetes** 링크로 넘어간다.

| 줄 | 패널 |
|---|---|
| ① 상태 타일 | 서비스 상태(UP 파드 수), 발생 중 알람(P1 / P2·P3), 전체 요청, 5xx 비율, p95 응답시간, 보상 pending·DLQ, 재시작(1h)·OOM |
| ② 추세 | 서비스별 요청·5xx 비율·p95·p99 응답시간 |
| ③ 포화도 | 확장 여유(HPA 현재/최대), 파드 CPU(requests 대비), 노드 수·Pending 파드, Hikari 커넥션 풀, Redis 메모리, RDS CPU |
| ④ 오류 로그 | `Connection is not available`, `reward apply failed`, `reward stream read failed`, `moved to DLQ` 1분당 건수 (Loki 문자열 검색) |

- **발생 중 알람** 은 Prometheus 의 `ALERTS` 지표라 Alertmanager 가 없는 dev 에서도 나온다. 목록은 Alerting → Alert rules.
- **응답시간** 은 p95(기록 규칙 `job:http_server_requests:p95_5m`, 지연 알람과 같은 값). 추세 패널에는 p99 를 점선으로 함께 그린다. 히스토그램이 든 앱 이미지(point-backend#63) 이전 시간대는 비어 있다.
- **확장 여유** 는 HPA·KEDA 가 있는 point-query·event-service 만 나온다.
- **Redis 최대치 선** 은 exporter 가 `maxmemory` 를 읽을 수 있을 때만 그려진다 (ElastiCache 는 `CONFIG` 명령 제한).

## 세부 대시보드 (#307)

메인에서 이상을 본 뒤 어디를 파고들지에 따라 연다. 모두 tag `point` → 메인 위쪽 **Point 상세** 링크에 나온다.

| 메인에서 이상한 것 | 여는 곳 | 보는 것 |
|---|---|---|
| 5xx · p95 · 서비스 상태 · 재시작 | `Point / 서비스 상세` (`서비스`·`파드` 변수) | URI별 요청·p95·4xx/5xx, 파드별 CPU·throttling·메모리·재시작·종료 원인, heap·GC·Tomcat 스레드, Hikari, 경고·오류 로그 |
| 보상 Stream · Hikari · Redis 메모리 · RDS CPU · 오류 로그, 응답 ↑ + CPU 여유 | `Point / 데이터` (`Redis`·`RDS`·`RDS 로그` 변수) | Redis 엔진 CPU·명령별 처리량·평균 시간·연결·eviction, 보상 적재(XADD) vs 처리(XACK)·pending·lag·DLQ, 서비스별 Hikari, RDS 9종, 느린 쿼리·락 대기 로그 |
| 확장 여유 · 노드 · Pending, 앱 5xx 0 인데 사용자 실패 | `Point / 확장 · 인프라` (`ALB` 변수) | ALB 요청·대상 응답시간 p95·ELB 5xx·거부 연결·정상 대상 수, HPA·KEDA 현재/목표/최대·지표÷목표, 파드 Ready 시간, Pending, 노드 풀별 예약률, 서비스별 throttling |

- `Point / 서비스 상세` 는 기존 `Point / 서비스 개요` 를 고친 것 (uid `point-overview` 그대로 → 북마크 유지). 서비스 전체 비교 패널은 메인으로, RDS 행은 `Point / 데이터` 로 옮겼다
- CloudWatch 패널(ElastiCache·RDS·ALB)은 dev·prod 가 같은 계정이라 두 환경이 모두 조회된다 → 위쪽 변수로 고른다. RDS 는 5분, ALB·ElastiCache 는 1분 단위
- **느린 쿼리 로그** 는 CloudWatch Logs `/aws/rds/instance/<DB>/postgresql` 을 Logs Insights 로 조회한다 (#194, 1초 초과·락 대기·데드락). 로그 그룹을 하나씩만 보므로 `RDS 로그` 변수는 단일 선택
- **lag**(아직 읽지 않은 보상)는 redis-exporter 가 내보낼 때만 나온다. 비어 있으면 pending 으로 본다
- Karpenter 지표(노드 생성 시간·Spot 회수)는 Karpenter ServiceMonitor 가 꺼져 있어 아직 없다

## RDS 패널

`Point / 데이터` 아래쪽 RDS 행은 CloudWatch(`AWS/RDS`)를 조회한다 — CPU·CPU 크레딧·커넥션·읽기·쓰기 지연·IOPS·디스크 대기열·여유 메모리·여유 스토리지.

- 5분 단위 지표라 몇 분 늦게 보인다. 실시간 확인은 앱 지표(HikariCP)로 한다.
- dev·prod 가 같은 AWS 계정이라 두 환경의 RDS 가 모두 조회된다 → 위쪽 **RDS** 변수로 볼 DB(`point-<env>-pg`)를 고른다. 기본값은 전체.
