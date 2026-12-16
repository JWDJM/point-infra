# 보안 설계

## 1. 계층별 통제

| 계층 | 통제 | 구현 |
|---|---|---|
| 엣지 | DDoS, 봇, Rate Limit | AWS Shield Standard, 리전 WAF(ALB 연결, `global/aws/waf` #209): Managed Rules(IP Reputation, Known Bad Inputs, Common, SQLi) + IP 별 Rate-based rule(전체 경로 + 인증 경로 `POST /api/auth/login`·`signup` 전용 5분 100건, #558) + 스캔 경로 탐지 규칙(`/.env`·`/.git`·`/actuator` 등, 라벨 `point:scanner-path`). 처음에는 COUNT 로 관찰 후 **규칙별로** 차단 전환(`global/aws/waf/locals.tf` 의 `rule_actions`). 현재 dev·prod 모두 Known Bad Inputs·스캔 경로(dev 먼저 전환·관찰 후 prod, 로그 분석 #397, 전환 #398)와 Rate-based(2026-12-14 KST, #407 — 정상 사용자 5분 최대 440건 vs 매크로 가정 IP 10,645건)를 차단, 나머지는 COUNT — Common 은 Grafana 오탐(`SizeRestrictions_BODY`). #558 부터 Common 은 그 규칙만 `rule_action_override` 로 COUNT 하고 dev 는 그룹을 차단(prod 는 dev 관찰 후), SQLi 는 dev 차단·prod COUNT, 인증 경로 Rate-based 는 dev·prod COUNT 로 시작. Rate-based 차단 중에는 prod 부하 테스트(부하 발생기 NAT EIP)도 막히므로 테스트 전에 `rate_limit` 을 count 로 되돌린다, 규칙에 걸린 요청만 CloudWatch Logs `aws-waf-logs-point-<env>` 에 기록(`authorization`·`cookie` 헤더 가림), 구독 필터 → Firehose 로 로그 아카이브 `cwlogs/waf/` 에 장기 보관 사본(`global/aws/waf/log_archive.tf`, #462). 인증 헤더 원문이 남는 요청 샘플(sampled requests)은 끔. **GCP DR**: Cloud Armor 보안 정책 `point-dr-armor`(`envs/gcp-dr-standby/cloud-armor.tf`, #230) 를 standby 에 미리 두고, GKE Gateway 백엔드에 `GCPBackendPolicy`(`k8s/overlays/gcp-dr/gateway.yaml`) 로 연결 — OWASP CRS 3.3 사전 구성 규칙(sensitivity 1) + `cve-canary` + IP 별 rate limit(AWS 와 같은 300초 2,000건, 넘으면 429) + AWS 와 같은 스캔 경로 규칙. 차단 여부는 AWS prod 와 맞춘다(cve-canary·스캔 경로 차단, 나머지 preview = AWS COUNT). AWS Rate-based 차단 전환(#407)은 아직 Cloud Armor rate limit 에 반영하지 않았다 (preview 유지). IP Reputation 대응(위협 인텔리전스)은 Cloud Armor Enterprise 전용이라 없음. 규칙에 걸린 요청은 LB 요청 로그(`enforcedSecurityPolicy`·`previewSecurityPolicy`)로 확인 |
| 네트워크 | 망분리, 최소 개방 | Private Subnet, SG 최소 포트, VPC Endpoint, 클라우드 간 VPN |
| 네트워크 | 밖으로 나가는 통신(egress) | VPC Flow Logs(#252), NetworkPolicy(#254), Route 53 Resolver DNS Firewall — 허용 목록 도메인만 이름 풀이, 나머지는 `dns_firewall_mode` 로 ALERT(기록)·BLOCK (`modules/aws/vpc/dns_firewall.tf`, #255). 현재 dev·prod BLOCK — dev ALERT 로그로 허용 목록 보충(CNAME 대상 신뢰 `TRUST_REDIRECTION_DOMAIN`, `time.aws.com`) 후 전환. Grafana 업데이트 확인·사용 통계(`grafana.com`·`stats.grafana.org`)는 일부러 막는다. prod 는 dev 와 같은 이미지·차트라 같은 목록으로 바로 BLOCK. 쿼리 로그 `/aws/route53resolver/<name>/query-logs` |
| 계정/권한 | 최소 권한, 장기 키 금지 | IAM Role + OIDC, EKS Pod Identity, GKE Workload Identity |
| K8s | 파드 권한 최소화 | Pod Security Standards(restricted), NetworkPolicy, non-root 이미지 (non-root·securityContext 적용. AWS point 네임스페이스는 NetworkPolicy 기본 차단 + 필요한 통신만 허용 — `k8s/components/aws/network-policy.yaml`, #254. PSS 라벨은 아직 없음) |
| 데이터 | 저장 암호화 | KMS(RDS, ElastiCache, EBS, ECR), GCP CMEK(Cloud SQL). EKS Secret 은 클러스터별 KMS 키(관리자 = 클러스터 관리자 목록), 노드 루트 EBS 는 aws/ebs — system 노드그룹은 코드에 명시 (#231) |
| 데이터 | 전송 암호화 | TLS 1.2+, RDS `rds.force_ssl=1`, ElastiCache 전송 암호화, Cloud SQL SSL 필수, 논리 복제 접속 `sslmode=require` |
| 데이터 | 개인정보 | 이름·연락처 컬럼 애플리케이션 레벨 암호화, 로그 마스킹 |
| 시크릿 | 코드/이미지에 시크릿 금지 | Secrets Manager / Secret Manager + External Secrets Operator |
| 공급망 | 이미지 취약점 | Trivy(CI, CRITICAL·HIGH 중 패치가 있는 것이면 실패 — 아래 1-1), ECR 스캔 |
| 감사 | 변경 추적 | CloudTrail, GCP Audit Logs, EKS audit log, Git 이력 |

## 1-1. 이미지 취약점 정책 (#400)

| 항목 | 규칙 |
|---|---|
| CI 게이트 | point-backend·point-frontend `ci.yml` 의 Trivy: `severity: CRITICAL,HIGH`, `ignore-unfixed: true`, `exit-code: 1` — 패치가 나온 CRITICAL·HIGH 가 하나라도 있으면 push 하지 않는다. 패치가 없는 CVE 는 개발자가 고칠 수 없으므로 막지 않는다 |
| OS 패키지 | runtime 이미지는 빌드마다 OS 패키지를 올린다 (backend `apt-get upgrade` point-backend#74, frontend `apk upgrade` point-frontend#14). 베이스 이미지가 새로 나오기 전에 나온 보안 패치도 들어간다 |
| 예외 (`.trivyignore`) | 고칠 방법이 없거나 영향이 없을 때만. 한 줄에 CVE 하나, 바로 위 주석에 **사유·관련 이슈**, 끝에 **만료일** `exp:YYYY-MM-DD`(최대 30일 — 지나면 다시 막힌다). 추가·연장은 PR 리뷰 1명 이상 |
| 조치 기한 | 배포된 이미지에서 새로 발견된 CVE: CRITICAL 15일, HIGH 30일 (CISA BOD 19-02 기준). 기한 안에 고치지 못하면 위 예외 절차를 밟는다 |

```text
# 예: .trivyignore (리포 루트)
# 사유: 취약 함수(xyz)를 쓰지 않음 · 패치 대기 · point-backend#00
CVE-2026-00000 exp:2027-01-09
```

## 2. IAM 역할 목록 (AWS)

| Role | 신뢰 주체 | 권한 요약 |
|---|---|---|
| `gha-terraform-plan` | GitHub OIDC (point-infra 의 PR·main·`dr-production` environment(dr-failback verify), immutable sub 정확히 일치) | `ReadOnlyAccess` + state 버킷의 `*.tflock` 쓰기만 (`global/aws/github-oidc`) |
| `gha-dr-failback` | GitHub OIDC (point-infra 의 `dr-production` environment 만 — main 한정 + 승인자) | Name 태그 `point-prod-ops-terraform` 인스턴스에 `ssm:SendCommand`(`AWS-RunShellScript` 문서만) + 명령 결과 읽기 + `ec2:DescribeInstances`. 작업 서버가 관리자 권한이라 승인으로 통제한다 — 보내는 명령은 워크플로 파일에 고정, 같은 커밋의 `scripts/dr/failback/run.sh` 만 실행 (`global/aws/github-oidc`, ADR-0031) |
| `gha-terraform-apply` | GitHub OIDC (point-infra 의 environment `terraform-apply` 만 — environment 는 main 만 배포 허용 + 승인자 지정) | `AdministratorAccess` + deny 가드레일(IAM 사용자·Access Key 생성, state 버킷 삭제·버전 관리 해제 금지). 세션 최대 2시간 |
| `gha-ecr-push` | GitHub OIDC (point-backend·point-frontend 의 main 브랜치만, immutable sub 정확히 일치) | `ecr:GetAuthorizationToken` + 지정한 ECR 저장소에 push·레이어 읽기(`GetDownloadUrlForLayer`, ECR→AR 복사용)만 (`global/aws/github-oidc`) |
| `karpenter-controller` | Pod Identity | EC2 생성/삭제, SQS 인터럽트 큐 |
| `external-secrets` | Pod Identity | 특정 경로 Secrets Manager 읽기 |
| `<서비스>-app` (예: `user-service-app`) | Pod Identity | S3 특정 prefix — 쓰는 서비스가 정해지면 그 서비스 SA 에만 (ADR-0024) |

## 2-1. 서비스 계정 (GCP)

| SA | 신뢰 주체 | 권한 요약 |
|---|---|---|
| `gha-ar-push` | GitHub OIDC → WIF 풀 `github-actions` / 공급자 `github-oidc` (조건: JWDJM 조직 ID + point-backend·point-frontend 레포 ID + `refs/heads/main`). SA 에는 레포 ID 별 `principalSet` 으로 `roles/iam.workloadIdentityUser` | `point-apps` 저장소에만 `roles/artifactregistry.writer` (프로젝트 수준 권한 없음, 태그 삭제 불가). 키 없음 (`envs/gcp-dr-standby/github-wif.tf`) |
| `gha-tf-plan-gcp` | GitHub OIDC → WIF 풀 `github-actions` / 공급자 `github-terraform` (조건: JWDJM 조직 ID + point-infra 레포 ID). SA 가장은 OIDC sub 로 `...:pull_request`, `...:ref:refs/heads/main` 만 (AWS `gha-terraform-plan` 과 같은 값) | 프로젝트 `roles/viewer`·`roles/iam.securityReviewer`(IAM 정책 읽기 — viewer 에 버킷 IAM 조회가 없음), state 버킷 objectViewer + `.tflock` 객체에만 objectUser (IAM 조건). 키 없음 (`envs/gcp-dr-standby/terraform-ci.tf`, #147) |
| `gha-tf-apply-gcp` | 같은 공급자, sub `...:environment:terraform-apply` 만 (environment 의 배포 브랜치는 main 만) | gcp-dr-standby 리소스 종류별 역할만 — viewer, iam.securityReviewer, serviceUsageAdmin, workloadIdentityPoolAdmin, serviceAccountAdmin, artifactregistry.admin, secretmanager.admin + state 버킷 objectAdmin. **projectIamAdmin 없음** (공유 프로젝트에서 자기 권한 확대 방지 — CI SA 프로젝트 역할 변경은 사람이 §4.1 ⑤(1) 절차로). 키 없음 (#147) |
| (GSA 없음) ESO KSA `external-secrets/external-secrets` | GKE 클러스터의 Workload Identity Federation — KSA 를 IAM principal(`principal://.../<프로젝트 ID>.svc.id.goog/subject/ns/external-secrets/sa/external-secrets`)로 직접 지정 | Secret Manager `point-dr-<서비스>` 4개 칸에만 `roles/secretmanager.secretAccessor` (프로젝트 수준 권한 없음, `envs/gcp-dr-standby/app-secrets.tf`, #142) |

- `point-apps` 는 불변 태그(`docker_config.immutable_tags`)라 같은 태그를 덮어쓸 수 없다 (ECR IMMUTABLE 과 동일).
- **`point-apps` 에는 정리 정책이 없다 (이미지가 쌓인다).** ECR 은 불변이어도 수명주기 정책(최근 `keep_last` 개)으로 지울 수 있지만, AR 은 불변 태그를 켜면 태그 붙은 이미지를 정리 정책으로도 지울 수 없다. digest 일치(ECR=AR) 보장을 자동 정리보다 우선했다. Pilot Light 라 push 는 main 머지 때만이어서 증가량이 작다.
- 정리가 필요해지면 (수동, main 머지가 없는 시간에): ① `immutable_tags = false` PR → apply ② 오래된 `sha-` 태그 이미지 삭제 — **현재 overlay(`k8s/overlays/gcp-dr`)가 가리키는 태그와 직전 롤백용 태그는 남긴다** ③ `immutable_tags = true` 로 되돌리는 PR → apply. 해제 중에는 같은 태그 덮어쓰기가 막히지 않는다.
- 프로젝트의 다른 풀(OpsNow 용, GKE 자동 풀 `<프로젝트>.svc.id.goog`)은 이 Terraform 이 관리하지 않는다.

## 3. DB 계정 분리

| 계정 | 위치 | 권한 |
|---|---|---|
| `point_migrator` | RDS·Cloud SQL | `db-migration` Job 전용. `CREATE ON DATABASE`(스키마 생성) + `CREATE ON SCHEMA public`(Flyway 이력). 스키마·테이블 소유자 (ADR-0024) |
| `user_service` | RDS·Cloud SQL | `users` 스키마 DML |
| `point_command` | RDS·Cloud SQL | `point` 스키마 SELECT·INSERT·UPDATE. **`point_ledger` 는 SELECT·INSERT 만** → 원장 UPDATE/DELETE 를 DB 권한으로 막는다 (append-only) |
| `point_query` | RDS·Cloud SQL | `point` 스키마 SELECT 만 |
| `app_rw` | RDS | **사용 중단** (옛 core-service 계정). 기존 스키마·테이블 소유권을 `point_migrator` 로 넘긴 뒤 제거 — 절차는 `scripts/db/app-roles.sql` 4번 주석 (#60) |
| `dr_replicator` | RDS | `rds_replication`, 복제 대상 테이블 SELECT. Cloud SQL 구독이 이 계정으로 접속 (ADR-0020) |
| 구독 소유 계정 | Cloud SQL | `dr_subscription` 을 만든 관리 계정. 평시 쓰기는 구독 apply 뿐. 필요한 권한(`cloudsqlsuperuser` / `pg_create_subscription`)은 공식 문서 확인 필요 |
| `point_migrator` | Cloud SQL | **평시 LOGIN** — 평시 마이그레이션 Job `db-migration-cloudsql` 이 HA VPN 경유로 접속 (ADR-0025, #363) |
| `user_service`·`point_command`·`point_query` | Cloud SQL | **평시 NOLOGIN → Failover 시 LOGIN 전환** (`promote-cloudsql.sh`) |

- 계정·DB 수준 권한: `scripts/db/app-roles.sql` 을 RDS(`migrator_login=LOGIN` `app_login=LOGIN`)·Cloud SQL(`migrator_login=LOGIN` `app_login=NOLOGIN`)에서 각각 실행 — 논리 복제는 계정·GRANT 를 복제하지 않는다 (ADR-0020).
- 스키마·테이블 권한: 스키마가 생긴 뒤에만 걸 수 있으므로 `db-migration` 의 Flyway `afterMigrate.sql` 이 마이그레이션마다 다시 건다 (point-backend#26). DR 에서는 승격 직후 Job 이 Cloud SQL 에 건다.
- 평시 Cloud SQL 마이그레이션: EKS 의 `db-migration-cloudsql` Job 이 HA VPN 경유로 RDS 보다 먼저 적용한다 (ADR-0025, #363). `app-roles.sql` 실행은 ③ 절차(임시 psql 파드)로 사람이 한다

## 4. 보안 점검 체크리스트
- [ ] 퍼블릭 S3 버킷 0개
- [ ] 0.0.0.0/0 Inbound SG는 ALB 443만 (도메인·ACM 전에는 ALB 80 을 허용 CIDR 로만 개방)
- [ ] IAM Access Key 0개 (CI 포함)
- [ ] checkov High 이상 0건 또는 예외 사유 문서화
- [ ] 컨테이너 root 실행 0개
