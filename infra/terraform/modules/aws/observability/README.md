# modules/aws/observability

모니터링 스택(ADR-0026)의 클러스터 쪽 AWS 권한 + 계정 값이 필요한 Application. `envs/aws-<env>/30-cluster` 에서 호출한다.

| 만드는 것 | 내용 |
|---|---|
| Pod Identity `monitoring/loki` | Loki 버킷(`modules/aws/loki-storage`, 20-data) 읽기·쓰기 |
| Pod Identity `monitoring/grafana` | CloudWatch 지표·로그 읽기 (Grafana CloudWatch 데이터소스) |
| ArgoCD Application `loki` | 버킷 이름(계정 ID 포함)을 Git 에 쓸 수 없어 여기서 만든다 (#100). values 는 `k8s/platform/monitoring/loki/values.yaml` |

서비스계정 이름은 values 파일과 같아야 한다 (`k8s/platform/monitoring/README.md`). 나머지 모니터링 Application 은 Git(`k8s/argocd/aws-<env>/apps.yaml`).
입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
