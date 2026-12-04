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
- **p95** 는 앱이 `http.server.requests` 히스토그램을 내보내야 계산된다 (`MANAGEMENT_METRICS_DISTRIBUTION_PERCENTILESHISTOGRAM_HTTP_SERVER_REQUESTS=true`). 설정 전까지 p95 패널·지연 알람은 비어 있다.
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

## RDS 패널

`Point / 서비스 개요` 아래쪽 RDS 행은 CloudWatch(`AWS/RDS`)를 조회한다 — CPU·CPU 크레딧·커넥션·여유 메모리·여유 스토리지·읽기·쓰기 지연.

- 5분 단위 지표라 몇 분 늦게 보인다. 실시간 확인은 앱 지표(HikariCP)로 한다.
- dev·prod 가 같은 AWS 계정이라 두 환경의 RDS 가 모두 조회된다 → 위쪽 **RDS** 변수로 볼 DB(`point-<env>-pg`)를 고른다. 기본값은 전체.
