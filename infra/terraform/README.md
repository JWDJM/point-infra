# infra/terraform

상세 가이드: [docs/04-infrastructure/terraform-guide.md](../../docs/04-infrastructure/terraform-guide.md)

| 경로 | State | 생명주기 |
|---|---|---|
| `bootstrap/aws` | local → 이후 S3로 마이그레이션 | 1회 |
| `bootstrap/gcp` | local → 이후 GCS | 1회 |
| `global/aws/ecr` | S3 `aws/global/ecr` | 상시 (dev·prod 공용) |
| `global/aws/github-oidc` | S3 `aws/global/github-oidc` | 상시 (dev·prod 공용). GitHub OIDC 공급자 + `gha-ecr-push`·`gha-terraform-plan`·`gha-terraform-apply` 역할. **최초 1회만 관리자 로컬 apply** (부트스트랩, #105) |
| `global/aws/dns` | S3 `aws/global/dns` | 상시 (dev·prod 공용, #150). Route 53 zone `alliwant.store`(prevent_destroy) + 주소 레코드(`alliwant.store` → prod, `dev.alliwant.store` → dev Gateway ALB, ALB 가 없으면 건너뜀) + ACM 인증서 `alliwant.store`·`*.alliwant.store`(DNS 검증, dev·prod 공용. ALB 에는 LBC 가 listener hostname 으로 찾아 붙인다). **zone 의 NS 4개(output `name_servers`)는 가비아 네임서버 설정에 수동 등록.** CI apply 순서 맨 끝. ALB 가 다시 만들어지면 이 root 를 다시 실행(workflow_dispatch) |
| `global/aws/waf` | S3 `aws/global/waf` | 상시 (dev·prod, #209). 환경별 리전 WAF Web ACL `point-<env>-web-acl` + Gateway ALB 연결(태그로 조회, ALB 가 없으면 연결만 건너뜀) + 로그 `aws-waf-logs-point-<env>`. 환경별 값(COUNT/차단, rate limit, 알람 기준)은 `locals.tf`. 입구 CloudWatch 알람(ALB 5xx·4xx·트래픽 급증, WAF 스캔 경로 → SNS `point-<env>-alerts` → Slack, prod 만, #404)은 `alarms.tf`. CI apply 순서 `global/aws/dns` 뒤. ALB 가 다시 만들어지면 이 root 를 다시 실행(workflow_dispatch) |
| `envs/aws-dev/{10-network,20-data,30-cluster}` | S3 `aws/dev/<계층>` | 개발·검증. `30-cluster` 는 작업 후 destroy 가능 |
| `envs/aws-prod/{10-network,20-data,30-cluster}` | S3 `aws/prod/<계층>` | 운영 (옛 `aws-main`) |
| `envs/gcp-dr-standby` | GCS | 상시. Artifact Registry `point-apps`(불변 태그) + GitHub Actions WIF·`gha-ar-push` SA. DR 로그 아카이브(GCS + Cloud Logging sink, 60일, #448). **CI apply 대상 아님 → 최초 apply 는 관리자 1회 (GCP 부트스트랩)** |
| `envs/gcp-dr-compute` | GCS | **장애/훈련 시에만** |

구현 상태: ✅ 초안 작성 · 🟡 TODO 스텁
| 모듈 | 상태 |
|---|---|
| aws/vpc, aws/eks, aws/karpenter, aws/rds (RDS for PostgreSQL 16, ADR-0013), aws/elasticache, aws/ecr, aws/app-secrets, aws/argocd-bootstrap (30-cluster 에서 호출), aws/waf (`global/aws/waf` 에서 호출, #209), gcp/argocd-bootstrap | ✅ (apply 전, `terraform validate` 통과) |
| gcp/network, cloudsql, gke, shared/vpn | 🟡 |

## 설계(ADR) ↔ 현재 스캐폴딩 차이

아래 스캐폴딩은 ADR-0013~0015 이전 설계로 작성돼 있다. **실제 구현 단계에서 교체**하며, 그 전까지는 코드를 바꾸지 않는다. 문서(docs/)는 목표 설계 기준으로 쓰여 있다.

| 목표 설계 (문서 기준) | 현재 스캐폴딩 | 근거 |
|---|---|---|
| `modules/aws/waf` — 리전 WAF + Gateway ALB 연결 | ✅ `modules/aws/waf` + `global/aws/waf` (#209). Route 53·ACM 은 `global/aws/dns`(#150). 옛 스텁 `modules/aws/edge` 는 삭제 (#277) | ADR-0014, 0015 |
| DB 계정 생성 (서비스별 계정, ADR-0024) | `scripts/db/app-roles.sql` 수동 실행 (자동화 없음). 마이그레이션은 `k8s/base/db-migration` Job | ADR-0013, 0024 |

- 동작 확인용 구현은 이 레포가 아니라 `point-cloud-test/aws-eks` 에서 한다.
