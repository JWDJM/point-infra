# 구현 현황 (설계 ↔ 코드)

> 기준: **2026-12-04 KST 전면 갱신 (#201)** · point-infra `main`(#227 머지 후) · point-backend `main`(#61) · point-frontend `main`(#51). 실제 환경은 dev·prod 모두 동작 (prod `prod-sha-c2b1b4d`·`prod-sha-c2fae4a`)
> 다른 문서는 **목표 설계(ADR)** 기준으로 쓰여 있다. 이 문서는 "그중 무엇이 실제 코드로 있는가"만 기록한다.
> 문서와 코드가 다르면 ADR 이 우선이다 (AGENTS.md §6) — 아래 ❌/🟡 는 "문서를 고칠 곳"이 아니라 **구현할 곳**이다.
> 상태: ✅ 구현 · 🟡 일부/스텁 · ❌ 없음
> 이전 기준: 2026-11-23(최초) → 2026-11-29(ADR-0024 서비스 분리) → 2026-12-02(#137, CI/CD·Terraform 적용) 부분 갱신 · 2026-12-10(#403, VPC Endpoint·Flow Logs·WAF 차단 상태 · #398 prod WAF 차단 · #255 DNS Firewall dev) 부분 갱신

## 1. 한눈에 보기

| 영역 | 상태 | 요약 |
|---|---|---|
| 애플리케이션 (point-backend) | ✅ 핵심 경로 | 회원가입(비밀번호 대·소문자·숫자·특수문자, point-backend#58)·로그인(JWT + refresh token), 잔액·내역·사용, 출석, 퀴즈(**정답 검증** — 오답 422·1인 1회, point-backend#56 / 즉시 지급, ADR-0018), 원장 반영 Redis Stream(Lua 판정 + `XADD`, consumer group·재시도·DLQ·7일 보존, ADR-0019), 운영 API(로그인 필요, point-backend#57). **서비스 분리(ADR-0024) ✅**: user-service·point-command·point-query + db-migration(Flyway Job)·libs/common, 서비스별 DB 계정·권한(원장은 INSERT 만). asset·cs·대기열·환불은 없음 |
| 프론트엔드 (point-frontend) | ✅ 핵심 화면 | 로그인/가입(비밀번호 조건 체크 목록, point-frontend#48), 홈, 이벤트(오답 표시, point-frontend#49), 결제, 내역, 관리자(이벤트 현황은 조회 전용) |
| Terraform (AWS) | 🟡 | vpc, eks, rds(RDS for PostgreSQL 16 Multi-AZ, ADR-0013, #72), karpenter, elasticache, ecr, app-secrets, `argocd-bootstrap`(30-cluster, #93) 작성. **aws-dev·aws-prod 10·20·30 + global(ecr·github-oidc·dns·waf) 적용됨** — dev 는 상시 운영(ADR-0028, #125), 도메인 `alliwant.store`·`dev.alliwant.store` + ACM·HTTPS(#150), 리전 WAF Web ACL dev·prod(#209). VPC Endpoint(Interface 5종 + S3 Gateway, 계정 제한 정책) dev·prod 적용(#256), 나머지 AWS API 엔드포인트는 #300 |
| Terraform (GCP) | 🟡 | `envs/gcp-dr-standby` CI plan·apply 동작(WIF, `GCP_TF_ENABLED`, #147) — WIF·AR push SA·Secret Manager 칸. argocd-bootstrap 작성. network·cloudsql·gke·vpn 모듈은 스텁 (#171~#174 진행 중, network #191) |
| K8s / GitOps | 🟡 | base(서비스 4개, web, db-migration Job, maintenance), overlays(aws-dev·aws-prod·gcp-dr), Gateway API, ExternalSecret ✅. **prod 동작**: root-aws-prod(Karpenter·LBC·ESO·KEDA·모니터링 Application) + apps-aws-prod(Terraform 생성, 래퍼 `overlays/aws-<env>-ecr` 에서 ECR 주소 주입 #100) Synced/Healthy — dev·prod 모두. 모니터링 스택(kube-prometheus-stack·Loki·Alloy·redis-exporter) 동작, Grafana `/grafana`·ArgoCD `/argocd` Gateway 경로 노출(#139, #206), HTTPS 443 + 80 → 443 리다이렉트(#150) |
| CI/CD | 🟡 | 앱: 테스트·빌드·Trivy → ECR push(`dev-sha-*`) → dev bump PR, `promote`(`prod-sha-*` → prod bump PR) ✅ (#84, #126). ECR + Artifact Registry 이중 push ✅ (#107). infra: terraform-plan·apply(승인, `TF_ACTIVE_ENVS="dev prod"`, GCP standby, 30-cluster 로컬 예외 #116) ✅, plan PR 코멘트 ✅ (#203), drift-detect ✅ (#202). 브랜치 보호 미적용(#6 논의) |
| DR 복제 (`cdc/`) | ✅ 설정 SQL | 논리 복제 Publication(RDS)·Subscription(Cloud SQL) SQL (ADR-0020). 적용 자동화는 없음. sg-rds 규칙(Cloud SQL 대역)·RDS 파라미터(pg_cron, `max_slot_wal_keep_size`)는 `modules/aws/rds` ✅ (#72) |
| DR 자동화 | 🟡 | `dr-failover.yml` 단계 골격, SQL 2종(시퀀스·지갑) 작성. 셸 스크립트 5종은 TODO |
| 부하 테스트 | 🟡 | k6 S2·S3 만(정답 `QUIZ_ANSWER` 반영, #217), **`X-User-Id` 헤더 기반이라 현재 JWT 인증과 맞지 않음** — 다음 주 부하 테스트 작업 |
| 관측성 | 🟡 | kube-prometheus-stack(Prometheus·Grafana·Alertmanager) + Loki(S3)·Alloy(ADR-0026) + redis-exporter + CloudWatch 데이터소스(RDS 패널 #193, RDS 느린 쿼리 로그 #194), 대시보드 "Point / Main"·"Point / DB"·"Point / 상세 (실험)"(#413)·알람 규칙. **알람 수신처 없음(#200)**, 앱 p95 히스토그램 없음, dev 는 Alertmanager 끔 (ADR-0028) — 설정 `k8s/platform/monitoring/` |

## 2. 인프라

### 2.1 Terraform 모듈 (`infra/terraform`)
| 모듈 | 상태 | 비고 |
|---|---|---|
| `bootstrap/aws`, `bootstrap/gcp` | ✅ | S3 / GCS state 버킷 |
| `modules/aws/vpc` | ✅ | terraform-aws-modules/vpc `~> 6.0` (AWS provider `~> 6.0`). VPC Endpoint — Interface(sts·eks-auth·secretsmanager·ecr.api·ecr.dkr, 우리 계정 principal 만) + S3 Gateway(우리 계정 버킷 + AWS 관리 버킷 읽기만), ENI 는 prod 3 AZ·dev 1 AZ (#256). logs 등 나머지는 #300. VPC Flow Logs → CloudWatch Logs, ACCEPT·REJECT 전부 (#252). Route 53 Resolver DNS Firewall(허용 목록 ALLOW + 나머지 ALERT/BLOCK) + 쿼리 로그 — dev·prod BLOCK (#255) |
| `modules/aws/eks` | ✅ | terraform-aws-modules/eks `~> 21.0` (#79). API 엔드포인트 public(허용 CIDR 제한 TODO) |
| DB 모듈 | ✅ | `modules/aws/rds` — RDS for PostgreSQL 16 Multi-AZ, 파라미터 그룹(논리 복제·force_ssl·pg_cron·max_slot_wal_keep_size), sg-rds(EKS 노드 + Cloud SQL 대역 10.30.0.0/20), KMS, Secrets Manager 관리 비밀번호 (ADR-0013, 0020, #72). dev·prod 적용됨, 느린 쿼리·락 대기 로그 CloudWatch 내보내기 (#194) |
| `modules/aws/karpenter`, `elasticache`, `ecr`, `app-secrets` | ✅ | Karpenter AWS 쪽(IAM·SQS·EventBridge, Helm 은 ArgoCD), Valkey replication group, ECR 6개(IMMUTABLE·스캔, 수명주기: `prod-` 20개 우선 보존 + 전체 30개, #126), Secrets Manager 칸 (#80). prod 적용됨 |
| `modules/aws/waf` | ✅ | 리전 Web ACL(관리형 규칙 3종 + IP Rate-based + 스캔 경로 탐지, 규칙별 COUNT/BLOCK `rule_actions`, 기본 COUNT) + Gateway ALB 연결 + CloudWatch Logs. `global/aws/waf` 가 dev·prod 별로 호출 (#209). dev·prod 적용됨. 차단 상태: dev·prod 모두 Known Bad Inputs·스캔 경로 BLOCK (#398, 근거 로그 분석 #397 · prod 7일 매칭 4건 모두 `/.git` 스캔), Rate-based BLOCK (#407, 2026-12-14), 나머지(IP Reputation·Common)는 COUNT. #558: Common 오탐 규칙(`SizeRestrictions_BODY`)만 override 해 dev Common 차단, SQLi 관리형 그룹(dev 차단·prod COUNT), 인증 경로 Rate-based `rate-limit-auth`(dev·prod COUNT) 추가. 입구 CloudWatch 알람(ALB 5xx·4xx·트래픽 급증, WAF 스캔 경로 → Slack)은 prod 만 (#404). 옛 스텁 `modules/aws/edge` 는 삭제 (#277) |
| `modules/aws/argocd-bootstrap` | ✅ | helm_release ArgoCD(system 노드 고정) + root Application `root-aws-<env>` + 앱 Application `apps-aws-<env>`(kustomize.images 로 ECR 주소 주입, #100), 30-cluster 에서 호출 (#93) |
| `modules/gcp/argocd-bootstrap` | ✅ | helm_release ArgoCD + root Application `root-gcp-dr` + 앱 Application `apps-gcp-dr`(래퍼 `overlays/gcp-dr-ar`, kustomize.images 로 AR 주소 주입, #122). gcp-dr-compute 호출은 GKE 모듈과 함께 TODO |
| `modules/gcp/network`, `cloudsql`, `gke`, `shared/vpn` | 🟡 스텁 | 다른 팀원 진행 중 (#171~#174, network PR #191) |
| `envs/aws-{dev,prod}/{10-network,20-data,30-cluster}`, `global/aws/ecr` | 🟡 | 환경 × 계층 root (ADR-0023, #80). vpc / rds·elasticache·app-secrets / eks·karpenter·argocd-bootstrap 조립. **aws-dev·aws-prod 적용됨** (dev 는 system + general 노드 풀, ADR-0028). 30-cluster 는 CI 가 아닌 승인된 사람이 로컬 apply (AGENTS §4 예외, #116). vpn 은 TODO |

### 2.2 K8s / GitOps (`k8s/`)
| 항목 | 설계 | 현재 | 근거 |
|---|---|---|---|
| 트래픽 진입 | Gateway + HTTPRoute (`/api/events` → event-service, `/api/points/use` → point-command, `/api/points`·`/api/health` → point-query, `/api/system/{서비스}` → 각 서비스, `/api` → user-service, `/` → web — 경로 매칭만, HTTPRoute 는 sync-wave 2) | ✅ AWS · 🟡 GCP — `components/aws/gateway.yaml`·`overlays/gcp-dr/gateway.yaml` (AWS: `LoadBalancerConfiguration`·`TargetGroupConfiguration`, sg-alb·LBC Pod Identity 는 Terraform, dev·prod 동작. GCP: `HealthCheckPolicy`, GKE Gateway API 활성화는 gke 모듈 스텁이라 미확인). AWS HTTPS 443 리스너 ✅ (`components/aws`, 도메인은 overlay: `dev.alliwant.store`·`alliwant.store`, 인증서는 LBC 가 hostname 으로 ACM 조회, TLS 정책 `ELBSecurityPolicy-TLS13-1-2-2021-06`, #150), 80 → 443 리다이렉트(301) ✅, `/grafana` ✅ (#139), `/argocd` (ArgoCD rootpath 는 30-cluster apply 후 동작, #206) — GCP 는 도메인 후 | ADR-0014 |
| 프론트 | `k8s/base/web` (nginx 파드) | ✅ Deployment(2, non-root, `/healthz` probe)·Service·PDB, overlays aws-dev·aws-prod·gcp-dr 에 포함 (#15). 태그는 frontend CI dev bump·promote 가 바꾼다 (#126). 런타임 베이스 CVE 는 `apk upgrade` 로 단기 해결(frontend #14), stable 이동은 frontend #35 | ADR-0015 |
| DB 초기화 | 서비스별 계정 생성 + 마이그레이션 | 🟡 계정: `scripts/db/app-roles.sql` (운영자 수동 실행, 자동화 없음 — prod 는 2026-12-01 실행, 실행 경로는 #124 논의) · 마이그레이션: `base/db-migration` Job (ArgoCD Sync hook, wave 0) ✅ · 평시 Cloud SQL 적용 경로 없음 (#64) | ADR-0013, 0024 |
| 시크릿 | ExternalSecret `db-migration-db`·`user-service-db`·`point-command-db`·`point-query-db`·`event-secrets` | ✅ `overlays/aws-<env>/external-secrets.yaml` (Secrets Manager `point-<env>/<서비스>`), `platform/external-secrets` ClusterSecretStore `aws-sm` (#82). gcp-dr: `overlays/gcp-dr/external-secrets.yaml`(`point-dr-<서비스>` → 같은 Secret 이름) + ClusterSecretStore `gcp-sm` + 칸·ESO 읽기 권한 Terraform `gcp-dr-standby/app-secrets.tf` (#142, 2026-12-02 CI apply-gcp 로 적용), 값 등록 절차 dr-runbook §6 (#122) | ADR-0010 |
| event-service 시크릿 | `JWT_PUBLIC_KEY`·`ADMIN_API_TOKEN`·Redis 주입 | ✅ base deployment `secretRef: event-secrets` (#82) | — |
| 앱 설정 | Redis 주소 등 | ✅ `REDIS_HOST`·`REDIS_PORT` 는 Secret(`point-command-db`, `event-secrets`) — 엔드포인트가 환경·재생성마다 달라 Git 에 두지 않는다. `REWARD_STREAM_ENABLED` (aws=true, gcp-dr=false), `AUTH_COOKIE_SECURE` 는 aws 에서 기본값 true (HTTPS + 80 → 443 리다이렉트 후, #150) | ADR-0019 |
| 플랫폼 Application | LBC, ESO, KEDA, Karpenter, 모니터링 | ✅ `argocd/aws-<env>/apps.yaml`: karpenter(차트 1.15.3), karpenter-nodepools, aws-load-balancer-controller(3.6.3 + Gateway API CRD), external-secrets(2.15.0), keda(2.21.1) (#82). 모니터링: kube-prometheus-stack·loki·alloy·redis-exporter·monitoring-manifests (#113, #121), Loki 는 Terraform 이 만드는 Application (ADR-0027). ArgoCD 설치와 앱 Application(apps-aws-<env>)은 30-cluster 의 argocd-bootstrap (#93, #100) | ADR-0009, 0014 |
| Sync Window | 이벤트 시간 배포 금지 | ✅ `argocd/aws-prod/sync-window.yaml` (prod 만) | |
| KEDA | CPU (event-service, point-command, point-query, user-service) + 이벤트마다 임시 Cron PR · DR 의 point-query 는 HPA(CPU) | 🟡 event-service ScaledObject ✅, point-query ScaledObject(CPU) ✅ (#372), point-command ScaledObject(CPU) ✅ (#270), user-service ScaledObject(CPU) ✅ (#314) — Stream 적체 트리거 ❌ (Stream 이름이 동적) | ADR-0002, 0019 |
| maintenance (DR) | `/api/events/**` 503 | ✅ `base/maintenance` (nginx, LB 헬스체크용 `/healthz` 200) | ADR-0004 |
| PDB / probe / non-root | 모든 Deployment 필수 | ✅ user-service·point-command·point-query·event-service base | AGENTS.md |

### 2.3 CI/CD (`.github/workflows`, 각 레포)
| 워크플로 | 상태 | 비고 |
|---|---|---|
| backend `ci.yml` | ✅ | Gradle test(Testcontainers·ArchUnit), 이미지 빌드 + Trivy, ECR + Artifact Registry 이중 push(`dev-sha-<커밋>`, AR 은 WIF #107), dev bump PR(`overlays/aws-dev`, GitHub App `point-infra-bot`, point-infra `scripts/ci/open-bump-pr.sh`) (#84, #126) |
| backend `promote.yml` | ✅ | workflow_dispatch(`dev-sha-*`) → 같은 이미지에 `prod-sha-*` 추가(재빌드 없음) → prod bump PR(`aws-prod`, AR 이면 `gcp-dr`) (#126). 2026-12-02 실전 확인 |
| frontend `ci.yml` | ✅ | lint·typecheck·test·build, web 이미지 빌드 + Trivy, ECR push·dev bump PR (backend 와 같은 방식) |
| frontend `promote.yml` | ✅ | backend `promote.yml` 과 같은 방식 (web) |
| infra `terraform-plan.yml` | ✅ | fmt·tflint·checkov(차단 모드 + baseline, #275)·`init -backend=false`·validate ✅. 원격 plan ✅ (`TF_PLAN_ENABLED`, AWS root 중 `TF_ACTIVE_ENVS` 환경만, 30-cluster 는 validate 까지 #116). PR 코멘트 ✅ (#203, root 마다 하나·새 push 때 갱신, 리소스 주소·동작만, 계정 ID·ARN 가림) |
| infra `pr-title-lint.yml` | ✅ | Conventional Commits |
| infra `terraform-apply.yml` | ✅ | push main(infra/terraform/**)·수동 → plan → environment `terraform-apply` 승인 → apply. AWS root 중 `TF_ACTIVE_ENVS`(현재 `dev prod`) 환경의 10·20 + global(ecr·github-oidc·dns·waf). 30-cluster 제외(로컬 예외, #116). GCP `envs/gcp-dr-standby` 는 WIF(`gha-tf-plan-gcp`·`gha-tf-apply-gcp`) job — `GCP_TF_ENABLED` 켜짐 (#147) |
| infra `drift-detect.yml` | ✅ | 주 1회 + 수동, 운영 root plan → drift 이슈 (#202). 30-cluster 제외 (#116) |
| infra `dr-failover.yml` | 🟡 | 승인 환경·단계 골격 ✅, 호출하는 스크립트가 TODO |
| infra `dr-failback.yml` | 🟡 | 골격 |

### 2.4 DR 스크립트 (`scripts/dr`)
| 파일 | 상태 |
|---|---|
| `fix-sequences.sql`, `reconcile-wallet.sql` | ✅ |
| `promote-cloudsql.sh`, `record-rpo.sh`, `wait-ready.sh`, `smoke-test.sh`, `switch-dns.sh` | 🟡 TODO (`switch-dns.sh` 는 ADR-0016 결정 대기) |

## 3. 애플리케이션

### 3.1 API (point-backend 기준, 상세는 [api-spec](../03-development/api-spec.md))
| 구분 | 구현됨 | 설계에 있으나 없음 |
|---|---|---|
| 인증 | `signup`, `login`, **`refresh`, `logout`**, `jwks.json`, `GET /api/users/me` | 관리자 역할(JWT role) |
| 포인트 | `balance`, `history`(최근 20건), `use`(Idempotency-Key) | `history?cursor=` 페이지네이션, `POST /api/points/refunds` |
| asset / cs | — | `GET /api/assets`, `GET /api/cs/notices` (프론트 폴더도 비어 있음) |
| 이벤트 | `attendance`, `{id}/answers` | `GET /api/events/active`, 대기열 `{id}/queue`, `{id}/queue/me` |
| 이벤트 운영 | 생성 `POST /api/events/admin/{id}`(`X-Admin-Token`), 현황 `{id}/status`, local 전용 `{id}/open` | 시작 시각 예약 생성 Job, 관리자 역할(JWT role) |
| 운영·헬스 | `/api/system/{user,point-command,point-query,event}/{info,whoami}`, `/api/system/point-query/ledger` — **로그인(JWT) 필요** (point-backend#57), `/api/health`(point-query, 인증 없음), actuator | 관리자 역할로 제한 (JWT role) |

### 3.2 데이터·도메인
| 항목 | 상태 | 비고 |
|---|---|---|
| 스키마 (Flyway) | ✅ | users(app_user, user_credential, **refresh_token**), asset.linked_account, point(wallet, ledger, refund_request, reward_pending·event_settlement — ADR-0018 로 미사용), cs.notice, public.dr_heartbeat |
| `cs.inquiry`, `asset.asset_snapshot` | ❌ | [data-architecture](../01-architecture/data-architecture.md) 표에만 있음 |
| 개인정보 컬럼 암호화 (`users.app_user.name_enc`) | ❌ | 평문 저장 — 컬럼 주석·[security](../04-infrastructure/security.md)는 애플리케이션 레벨 암호화가 목표. 키 관리 방식 결정 포함 point-backend#62 (#201) |
| 원장 append-only + 멱등키 | ✅ | 원장 UPDATE/DELETE 코드 없음, `idempotency_key` UNIQUE, 동시성 테스트 있음 |
| 지갑 동시성 | ✅ | **비관적 락** (`SELECT ... FOR UPDATE`). `version` 컬럼은 증가만 하고 낙관적 락 판정에는 쓰지 않음 |
| 취소·환불·만료 | ❌ | `LedgerType` 에 `REFUND, EXPIRE, CANCEL` 정의만, `refund_request` 테이블만 존재 |
| 퀴즈 즉시 지급 (ADR-0018, ADR-0017 철회) | ✅ | consumer 테스트 (퀴즈·출석 즉시 반영, 키 길이 검증) |
| 대사 배치 (일 1회) | ❌ | 출석 비트맵↔원장, 지갑↔원장 합계, RDS↔Cloud SQL — [domain-model §4](../03-development/domain-model.md). DR 전환용 `reconcile-wallet.sql` 만 있음 |
| Redis 키 (ADR-0007) | 🟡 | 실제 키: `event:{id}:stock`·`participants`·`winners`·`amount`·`answer`(정규화된 정답, point-backend#56) (`{id}` 는 클러스터 해시태그), `attendance:{yyyyMMdd}` Bitmap(TTL 2일, `{날짜}` 해시태그), 보상 Stream `event:{id}:rewards`·`attendance:{yyyyMMdd}:rewards`, 등록 Set `reward:streams`, DLQ `reward:dlq` (ADR-0019). `reward:streams` 의 종료된 이벤트 정리는 없음. 이벤트 키 TTL = 마감(`event:{id}:ends`) + 1일 (운영 생성 API 만 설정, 보상 Stream 제외). **`event:{id}:queue` 없음** |

### 3.3 인증·세션
| 항목 | 상태 | 비고 |
|---|---|---|
| access token | ✅ | RS256 JWT 15분, 브라우저 메모리. event-service 는 공개키(`JWT_PUBLIC_KEY`) 또는 JWKS 로 자체 검증 |
| refresh token | ✅ | 256bit 랜덤 14일, DB 에 SHA-256 해시만, **재발급 시 교체(rotation)**, HttpOnly·SameSite=Strict 쿠키(`Path=/api/auth`), 로그아웃 시 폐기. DR 복제 대상 아님 (Failover 후 재로그인) |
| 프론트 연동 | ✅ | 401 → refresh 1회 재시도(동시 호출 합침), 새로고침 시 복원 |
| 재사용 탐지 (token family 폐기) | ❌ | 폐기된 refresh 토큰 재사용 시 401 만 |
| 서명 키 교체 (`kid`, 다중 키 JWKS) | ❌ | 키 1개 |
| 프론트 이벤트 화면 | ✅ | `GET /api/events/{id}/status` 만 호출 (모든 프로필). 관리자 패널은 조회 전용 — 이벤트 생성은 event-day 런북의 관리자 API (point-frontend#4) |

## 4. 테스트
| 레벨 | 상태 | 비고 |
|---|---|---|
| Unit / Integration (Testcontainers) | ✅ | 인증 흐름, JWT, 멱등성 동시성, consumer, Redis 동시성(출석·퀴즈) |
| Architecture (ArchUnit) | ✅ | `ModuleBoundaryTest` |
| IaC | 🟡 | 정적 검증 + 원격 plan (PR 코멘트 #203), apply 는 승인 게이트 (#105, #116), 주 1회 drift 감지 (#202). Terraform 테스트(`terraform test`)는 없음 |
| Load (k6) | 🟡 | S2·S3 스크립트만(정답 `QUIZ_ANSWER`, #217), 인증이 `X-User-Id` 헤더 → **JWT(`Authorization: Bearer`) 로 전환 필요**. S1·S4~S6 없음 |
| Chaos / DR 훈련 | ❌ | 기록 없음 |
| 세션 유지 (파드 축소·롤링 중 로그인 유지) | ❌ | 시나리오 미정의 |

## 5. 구현 시 참고 — EKS 검증 환경에서 확인된 사항
point-infra 밖의 검증 환경에서 실제로 구축하며 확인한 것. 이 레포에 구현할 때 같은 문제를 피하기 위한 메모.

| 항목 | 확인된 내용 |
|---|---|
| `app_rw` 권한 | Flyway 가 `app_rw` 로 스키마·테이블을 만든다 → `GRANT CONNECT, CREATE ON DATABASE` 와 함께 **PostgreSQL 15+ 는 `GRANT USAGE, CREATE ON SCHEMA public`** 도 필요 (없으면 `permission denied for schema public`) |
| db-init Job SQL | K8s 는 `command`/`args` 의 `$$` 를 `$` 로 바꾼다 → `DO $$` 대신 `DO $do$ ... $do$` |
| db-init 를 ArgoCD hook 으로 | PreSync Job 이 읽는 Secret 을 만드는 ExternalSecret 도 PreSync hook 이어야 한다 (일반 리소스는 hook 뒤에 생성 → 교착). **`db-migration` Job(Sync hook, wave 0)도 같다** — ExternalSecret `db-migration-db` 를 만들 때 sync-wave `-1` 로 둔다 (같은 wave 면 Secret 이 없어 Job 이 재시도하다 늦어진다) |
| 서비스 JWT 검증 | `JWT_PUBLIC_KEY` 가 `JWT_JWK_SET_URI` 보다 우선. 공개키는 user-service 개인키(PKCS#8)와 같은 쌍 (point-command·point-query·event-service 공통) |
| local 프로필 오버라이드 | `application-local.yml` 의 고정값이 `${ENV}` 자리표시자를 이긴다 → 속성 직접 지정 환경변수(하이픈 제거 — 예: `app.auth.cookie-secure` → `APP_AUTH_COOKIESECURE`) 사용 |
| Karpenter IAM | 컨트롤러 정책이 관리형 정책 한도(6,144자)를 넘음 → EKS 모듈 karpenter 서브모듈 `enable_inline_policy = true` |
| 노드 SG | EKS 모듈 기본 노드 간 허용은 1025-65535 + 53 → 컨테이너 포트는 1025 이상 사용 |
| DB 서브넷 라우트 | VPC 모듈은 `create_database_subnet_route_table = true` 가 아니면 Data 서브넷을 private(NAT) 라우트에 붙인다 → 3-Tier 격리 깨짐 |
| SG 규칙 `for_each` | 아직 생성 전인 SG ID 를 `for_each` 키로 쓰면 첫 plan 실패 → `count` |
