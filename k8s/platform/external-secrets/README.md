# External Secrets Operator

| 환경 | SecretStore | 소스 |
|---|---|---|
| aws-dev / aws-prod | `ClusterSecretStore/aws-sm` (`cluster-secret-store.yaml`) | AWS Secrets Manager `point-<env>/<서비스>` (Pod Identity — `modules/aws/eks`) |
| gcp-dr | `ClusterSecretStore/gcp-sm` (`gcp-dr/cluster-secret-store.yaml`) | GCP Secret Manager `point-dr-<서비스>` — ESO 컨트롤러 KSA 를 IAM principal 로 직접 지정(Workload Identity Federation for GKE, GSA 없음), 칸·권한은 Terraform `envs/gcp-dr-standby/app-secrets.tf` (#142). 값 등록 절차: `docs/06-disaster-recovery/dr-runbook.md` §6 |

- 설치: ArgoCD Application `external-secrets` (`k8s/argocd/aws-<env>/apps.yaml`), Helm values `values.yaml` (system 노드그룹 고정, ADR-0022). gcp-dr 는 `k8s/argocd/gcp-dr/apps.yaml` + `values-gcp-dr.yaml` (노드 배치는 GKE 모듈 구현 때)
- `ExternalSecret` 은 `k8s/overlays/aws-<env>/external-secrets.yaml` — Secrets Manager 의 JSON 을 키 그대로 펼친다 (`dataFrom.extract`)
- 같은 Secret 이름을 양쪽 클라우드에서 만든다 → 앱 매니페스트는 환경과 무관
- Secrets Manager 칸(이름만)은 Terraform `modules/aws/app-secrets` (`envs/aws-<env>/20-data`). **값은 Terraform 에 넣지 않는다** (state 평문)

| K8s Secret | Secrets Manager | 계정 | 키 |
|---|---|---|---|
| `db-migration-db` | `point-<env>/db-migration` | `point_migrator` | `DB_URL`, `DB_USERNAME`, `DB_PASSWORD` |
| `user-service-db` | `point-<env>/user-service` | `user_service` | + `JWT_PRIVATE_KEY` (서명 키는 user-service 만) |
| `point-command-db` | `point-<env>/point-command` | `point_command` | + `JWT_PUBLIC_KEY`, `REDIS_HOST`, `REDIS_PORT` (보상 Stream consumer) |
| `point-query-db` | `point-<env>/point-query` | `point_query` | + `JWT_PUBLIC_KEY` |
| `event-secrets` | `point-<env>/event-service` | — (DB 없음) | `JWT_PUBLIC_KEY`, `ADMIN_API_TOKEN`, `REDIS_HOST`, `REDIS_PORT` |
| `grafana-admin` (monitoring ns) | `point-<env>/grafana` | — | `admin-user`, `admin-password` (Grafana 로그인, #210) |
| `argocd-secret` (argocd ns, **Merge** — 차트 Secret 에 키만 추가) | `point-<env>/argocd` | — | `admin.password` ← `adminPassword`(bcrypt 해시), `admin.passwordMtime` ← `adminPasswordMtime` (ArgoCD admin 로그인, #381 — `k8s/platform/argocd/README.md`) |
| `alertmanager-slack` (monitoring ns) | `point-prod/alertmanager` (**prod 만**) | — | `slack-webhook-url` (Slack `#point-alert` Incoming Webhook, #200) |
| — (K8s Secret 없음, 운영자 전용) | `point-prod/dr-replicator` (**prod 만**) | `dr_replicator` | `password` — `cdc/publication.sql` 실행·Cloud SQL 구독 접속 정보에 쓴다 (#321, #297) |
| — (K8s Secret 없음, 작업 서버 전용) | `point-prod/dr-cloudsql-admin` (**prod 만**) | Cloud SQL `postgres` (관리 계정) | `password` — `dr-failback.yml` 이 작업 서버에서 읽어 Failback 임시 파드에만 넘긴다 (ADR-0031, #543) |
| — (K8s Secret 없음, 작업 서버 전용) | `point-prod/dr-smoke` (**prod 만**) | DR 스모크 테스트 계정 | `email`·`password` — `dr-failback.yml` ② 의 AWS 스모크에서 작업 서버가 읽는다 (prod ALB 허용 IP 안, #553) |
| `db-migration-cloudsql-db` | `point-prod/db-migration` (**prod 만**, 키 `CLOUDSQL_DB_URL` 추가) | `point_migrator` (Cloud SQL) | `DB_URL` ← `CLOUDSQL_DB_URL`, `DB_USERNAME`, `DB_PASSWORD` (ADR-0025, #363) |

- `DB_URL` = `jdbc:postgresql://<envs/aws-<env>/20-data output rds_endpoint>:5432/point?sslmode=require` (`rds.force_ssl=1`)
- `REDIS_HOST` 는 ConfigMap 이 아니라 Secret 에 둔다 — ElastiCache 엔드포인트가 환경·재생성마다 달라 Git 에 쓰지 않는다
- `REDIS_HOST` 값은 **TLS primary 엔드포인트 `master.<복제 그룹 ID>.<…>.cache.amazonaws.com`** (전송 암호화를 켠 뒤 AWS 가 알려 주는 이름). 앱은 `REDIS_SSL_ENABLED=true`(components/aws ConfigMap)로 TLS 접속하고 인증서 이름을 검사한다 — 예전 형식(`<id>.<…>.ng.0001.…`)은 쓰지 않는다 (#197)
- `JWT_PRIVATE_KEY`(PKCS#8 PEM) / `JWT_PUBLIC_KEY`(X.509 PEM) 는 같은 키 쌍. 양쪽 클라우드에 **같은 값** — Failover 후에도 기존 토큰이 유효
- `ADMIN_API_TOKEN`: 이벤트 생성 API(`POST /api/events/admin/{id}`)의 `X-Admin-Token`. 없으면 생성 API 가 항상 403 (기동은 된다)
- 적용 순서: `scripts/db/app-roles.sql` 실행(계정) → 칸에 값 입력 → db-migration Job 이 권한(afterMigrate)을 건다 → 서비스 기동
- 값 확인은 해시 비교로 (평문 출력 금지)
