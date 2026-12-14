# Terraform 가이드

## 1. 디렉터리 구조

> 아래 구조는 목표 설계 기준이다. 현재 스캐폴딩과의 차이: [infra/terraform/README](../../infra/terraform/README.md)

```
infra/terraform/
├── bootstrap/
│   ├── aws/              # S3 state 버킷 (버전관리, 암호화)
│   └── gcp/              # GCS state 버킷 (AWS 비의존)
├── modules/
│   ├── aws/
│   │   ├── vpc/          # 3-tier subnet, NAT, S3 Gateway Endpoint (Interface Endpoint 는 필요 시)
│   │   ├── eks/          # 클러스터, system Managed NodeGroup(AL2023, taint CriticalAddonsOnly — ADR-0022), 애드온, Access Entry, Pod Identity(LBC·ESO·EBS CSI), sg-alb
│   │   ├── karpenter/    # IAM(Pod Identity), 노드 역할, SQS(Interruption)·EventBridge — Helm 은 ArgoCD
│   │   ├── rds/          # PostgreSQL 16 Multi-AZ, 파라미터 그룹(logical replication, force_ssl, pg_cron, max_slot_wal_keep_size), KMS, sg-rds
│   │   ├── elasticache/  # Valkey replication group, sg-redis(규칙 없음)
│   │   ├── app-secrets/  # Secrets Manager 빈 칸 (값은 Terraform 밖에서)
│   │   ├── ecr/          # db-migration, user-service, point-command, point-query, event-service, web
│   │   ├── waf/          # 리전 WAF Web ACL + Gateway ALB 연결 + 로그 (global/aws/waf 에서 환경별 호출, #209)
│   │   └── argocd-bootstrap/  # ArgoCD + root Application + 앱 Application(ECR 주소 주입, #100). 그 아래 LB Controller·External Secrets·KEDA 는 Git
│   ├── gcp/
│   │   ├── network/      # VPC, subnet, PSA, Static IP
│   │   ├── cloudsql/
│   │   ├── gke/
│   │   └── argocd-bootstrap/  # ArgoCD + root Application + 앱 Application(AR 주소 주입, #122)
│   └── shared/
│       └── vpn/          # AWS VPN ↔ GCP HA VPN (양쪽 provider 사용)
├── global/
│   └── aws/
│       ├── ecr/          # ECR (dev·prod 공용) — state: S3 aws/global/ecr
│       ├── github-oidc/  # GitHub OIDC 공급자 + gha-ecr-push·gha-terraform-plan·gha-terraform-apply 역할 (dev·prod 공용) — state: S3 aws/global/github-oidc
│       ├── dns/          # Route 53 zone + 환경별 주소 레코드 + ACM (#150) — state: S3 aws/global/dns
│       └── waf/          # 환경별 리전 WAF Web ACL + Gateway ALB 연결 + 로그 (#209) — state: S3 aws/global/waf
└── envs/
    ├── aws-dev/          # 개발·검증 (ADR-0023) — 계층별 root, state: S3 aws/dev/<계층>
    │   ├── 10-network/   #   vpc
    │   ├── 20-data/      #   rds, elasticache, app-secrets
    │   └── 30-cluster/   #   eks, karpenter, 노드 SG → RDS·Redis 규칙, argocd-bootstrap
    ├── aws-prod/         # 운영 (옛 aws-main) — 같은 구조, 값만 다름
    ├── gcp-dr-standby/   # state: GCS (상시)
    └── gcp-dr-compute/   # state: GCS (장애 시 apply, 복구 후 destroy)
```

## 2. State 전략 (가장 중요)

| 환경 | Backend | 이유 |
|---|---|---|
| `aws-dev/*`, `aws-prod/*`, `global/aws/{ecr,github-oidc,dns,waf}` | S3 (`use_lockfile = true`, Terraform 1.10+ 네이티브 락), key `aws/<env>/<계층>/terraform.tfstate` (global 은 `aws/global/<root>/terraform.tfstate`) | 표준. 환경 × 계층마다 state 분리 (ADR-0023) |
| `gcp-dr-standby` | GCS | AWS 장애와 무관하게 접근 |
| `gcp-dr-compute` | GCS | **DR 실행 시 AWS 접근 불가 상황에서 apply 해야 함** |
| `shared-vpn` | S3, key `shared/vpn/terraform.tfstate` | AWS·GCP 양쪽 리소스. AWS 가 살아 있을 때만 의미가 있는 복제 경로 (#265) |

- 환경 간 값 참조는 `terraform_remote_state` 대신 **명시적 변수/출력 파일**로 전달 → DR 시 AWS state 조회 실패로 막히는 상황 방지.
  - 예: `gcp-dr-compute`는 `gcp-dr-standby`(GCS)의 출력만 참조한다.
- **예외: 같은 AWS 환경 안의 계층 사이**(`20-data` → `10-network`, `30-cluster` → `10-network`·`20-data`)는 `terraform_remote_state` 를 쓴다 (ADR-0023). 다른 환경(dev ↔ prod)이나 GCP 는 읽지 않는다.
- **예외: `shared-vpn`** 은 `aws-prod/10-network`(S3, `vgw_id`)와 `gcp-dr-standby`(GCS, `network_name`·`router_name`)를 `terraform_remote_state` 로 읽는다. 읽는 방향은 shared-vpn → 양쪽 한 방향뿐이고, standby·compute 는 shared-vpn 을 참조하지 않는다 (ADR-0010).

### AWS 계층 (ADR-0023)

| 계층 | 담는 것 | 바뀌는 빈도 / 지우는 주기 |
|---|---|---|
| `10-network` | VPC, 서브넷, NAT, VPC 엔드포인트(S3 Gateway·Interface 5개, 정책 포함), Flow Logs | 거의 없음 / 환경 전체 정리 때 |
| `20-data` | RDS, ElastiCache, Secrets Manager 칸 (SG 는 규칙 없이) | 드묾 / 환경 전체 정리 때 (prod 는 삭제 보호) |
| `30-cluster` | EKS, 노드그룹, Karpenter AWS 쪽, Pod Identity, sg-alb, **노드 SG → RDS·Redis 규칙**, ArgoCD + root Application (helm provider) | 자주 / dev 는 작업 후 destroy 가능 (ALB·Karpenter 노드 먼저 정리) |

- "접속하는 쪽이 자기 문을 연다": 20 의 SG 에 30 이 인바운드 규칙을 추가한다 → 20 ↔ 30 순환 의존이 없고, 30 을 지우면 DB 가 자동으로 닫힌다.
- 계층의 `outputs.tf` 는 위 계층이 읽는 "공개 API" — 이름을 바꾸면 위 계층이 깨진다. 비밀값은 output 에 넣지 않는다.

| 환경별 값 | dev | prod |
|---|---|---|
| VPC | `10.11.0.0/16` | `10.10.0.0/16` |
| NAT | 1개 | AZ별 |
| RDS | `db.t4g.micro`, 단일 AZ, 백업 1일, 삭제 보호 끔 | `db.t4g.medium`, Multi-AZ, 백업 7일(PITR), 삭제 보호 + 최종 스냅샷, **AWS Backup 일간 35일·월간 1년** (#236) |
| ElastiCache | 1노드 | 2노드 Multi-AZ |
| ElastiCache 전송 암호화(TLS) | 켬, **`required`** (평문 차단) (#197) | 켬, **`required`** (평문 차단) (#197) |
| Secrets Manager 복구 기간 | 0일 (즉시 재생성) | 7일 |
| system 노드(컨트롤러 전용) / 로그 보관 | t3.medium 2~3 / 7일 | t3.medium 2~4 / 30일 |
| Karpenter NodePool 상한 general / event / monitoring | 8 / 16 / 4 vCPU | 32 / 400 / 16 vCPU |

## 3. 환경 분리 이유 — 왜 GCP를 standby / compute 둘로 나눴나

| 구분 | standby | compute |
|---|---|---|
| 생명주기 | 항상 존재 | 장애 시 생성 → 복구 후 삭제 |
| 리소스 | VPC, Cloud SQL, VPN, Static IP, Artifact Registry, Secret Manager | GKE, Node Pool, Cloud NAT, ArgoCD |
| apply 빈도 | 낮음 | DR 훈련/실제 장애 |
| blast radius | 실수로 destroy 시 DR DB 소실 → `prevent_destroy` | destroy가 정상 동작 |

## 4. 코딩 규칙

- 모든 모듈: `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf`, `README.md`
- provider / 모듈 버전 고정 (`~>` 사용)
- 공통 태그/라벨: `project=point-platform`, `env`, `owner`, `cost-center`, `managed-by=terraform`
- `terraform fmt`, `tflint`, `checkov`(보안 정적 분석)을 CI에서 강제
- Checkov 는 차단 모드다 (#275). 위반이 나오면 고치거나, 따르지 않을 이유가 있으면 skip 한다 — **skip 에는 이유를 반드시 적는다**
  - 리소스 하나에만 해당: 그 블록 안에 `#checkov:skip=<ID>:<이유>` (예: dev 만 끈 설정, Terraform 밖 리소스를 가리키는 alias)
  - 팀이 정책으로 따르지 않기로 한 것(관리형 키 대신 CMK 등): 루트 `.checkov.yaml` 의 `skip-check` 에 이유 주석과 함께
  - 고칠 빈틈: `infra/terraform/.checkov.baseline` 에 있다 — 이미 있는 위반만 통과시키고 새 위반은 막는다. 고치면 baseline 에서 그 항목을 지운다 (다시 만들 때: CI 와 같은 Checkov 버전으로 `checkov -d infra/terraform --config-file .checkov.yaml --create-baseline`)
- 콘솔 수동 변경 금지 → 주 1회 `plan` Drift 감지 워크플로

## 5. 실행 순서 (최초 구축)

```bash
# 1. state 저장소
cd infra/terraform/bootstrap/aws && terraform init && terraform apply
cd infra/terraform/bootstrap/gcp && terraform init && terraform apply
# 2. CI 인증 부트스트랩 — 로컬 apply 는 이 root 의 최초 1회만 허용 (관리자, #105)
#    CI 가 apply 하려면 OIDC 역할이 먼저 있어야 해서 생기는 순환을 끊는 예외. 이후는 terraform-apply.yml 이 apply
cd infra/terraform/global/aws/github-oidc && terraform init -backend-config="bucket=<state 버킷>" && terraform plan -out=tfplan && terraform apply tfplan
#    → output 의 역할 ARN 을 GitHub Secrets 에 등록, environment terraform-apply 설정 후 TF_APPLY_ENABLED=true
# 3. AWS 공용 → 환경별 계층 순서 (dev 먼저, 검증 후 prod). 여기부터는 CI(terraform-apply.yml)가 apply
#    CI 는 vars.TF_ACTIVE_ENVS(예: "prod")에 있는 환경만 다룬다. 새 환경은 10·20 을 apply 한 뒤 목록에 추가 (#116)
#    예외: 30-cluster 는 CI 가 apply 하지 않는다 — helm_release(ArgoCD)가 EKS API 에 접속해야 하는데 runner IP 가
#    api_allowed_cidrs 밖이다. 승인된 사람이 plan·apply (AGENTS §4 예외, #116) — 팀 공용 작업 서버에서 (아래 "30-cluster 를 실행하는 곳", #232)
cd infra/terraform/global/aws/ecr && terraform init && terraform apply
for l in 10-network 20-data 30-cluster; do (cd infra/terraform/envs/aws-dev/$l && terraform init && terraform apply); done
#    30-cluster apply 가 ArgoCD 까지 설치한다 → root-aws-<env> 가 k8s/argocd/aws-<env> 를 sync (Karpenter → NodePool·LBC·ESO·KEDA)
#    앱 Application apps-aws-<env> 도 30-cluster 가 만든다 — overlay 의 ACCOUNT_ID 자리표시자를 aws_caller_identity 로 만든 ECR 주소로 덮어쓴다 (#100)
#    destroy 는 역순 (30 → 20 → 10). 30 을 지우기 전에 클러스터 안의 Gateway(ALB)·NodePool(Karpenter 노드)을 먼저 지운다 — 절차는 아래 "30-cluster 재생성"
# 4. DR Standby (VPN 은 4-1 에서 따로 만든다)
#    CI 인증 부트스트랩 (#147, AGENTS §4.1 ⑤(1)) — 관리자가 Cloud Shell 에서 1회. CI 자격 증명 리소스만 -target 으로 만든다
#    terraform.tfvars: project_id, github_org_id, github_repository_ids(point-backend·point-frontend·point-infra), gcp_state_bucket
cd infra/terraform/envs/gcp-dr-standby && terraform init -backend-config="bucket=<GCS state 버킷>"
terraform plan -out=tfplan \
  -target=google_iam_workload_identity_pool_provider.terraform \
  -target=google_service_account.terraform_plan -target=google_service_account.terraform_apply \
  -target=google_project_iam_member.terraform_plan_viewer -target=google_project_iam_member.terraform_plan_security_reviewer \
  -target=google_project_iam_member.terraform_apply \
  -target=google_storage_bucket_iam_member.terraform_plan_state_read -target=google_storage_bucket_iam_member.terraform_plan_state_lock \
  -target=google_storage_bucket_iam_member.terraform_apply_state \
  -target=google_service_account_iam_member.terraform_plan_wif -target=google_service_account_iam_member.terraform_apply_wif
#    → 생성만·destroy 0 확인 후 apply, 결과를 #147 에 기록 → output gcp_tf_* 를 point-infra Variables 에 등록, GCP_TF_ENABLED=true
#    나머지(예: app-secrets.tf)는 terraform-apply.yml 수동 실행(root envs/gcp-dr-standby)으로 CI 가 apply 한다
#    CI apply SA 에는 projectIamAdmin 이 없다 → CI SA 의 프로젝트 역할(terraform-ci.tf)을 바꾸는 변경은 사람이 같은 절차로
# 4-1. shared-vpn — aws-prod/10-network(VGW, #264)와 gcp-dr-standby(Cloud Router)가 apply 된 뒤 (#265)
#    AWS·GCP provider 를 함께 쓴다. terraform.tfvars: gcp_project_id, state_bucket, gcp_state_bucket
#    CI(terraform-apply.yml shared job)가 AWS OIDC + GCP WIF 를 한 job 에서 받아 apply — AWS·GCP root apply 뒤에 실행 (#296)
#    사람 apply 예외 없음. 첫 apply 도 CI: gh workflow run terraform-apply.yml -R JWDJM/point-infra -f root=envs/shared-vpn
#    destroy 해도 prod·standby 리소스에는 영향 없음 (복제만 끊긴다)
# 5. DR Compute — 평시 실행하지 않음. DR 훈련 시 dr-failover 워크플로가 실행.
```

### 구현 시 놓치기 쉬운 순서·인증 요구사항
| 항목 | 요구사항 |
|---|---|
| EKS 애드온 순서 | `vpc-cni`(Prefix Delegation), `eks-pod-identity-agent` 는 `before_compute = true` — 노드 그룹보다 먼저 설치돼야 첫 노드부터 설정이 적용된다. 늦게 붙으면 기존 노드는 IP 한도가 그대로이고 Pod Identity 자격 증명을 못 받는다 |
| VPC CNI NetworkPolicy | `vpc-cni` 애드온에 `enableNetworkPolicy = "true"` (#254). 노드 에이전트가 NetworkPolicy 를 집행한다. 애드온 설정이 바뀌면 `aws-node` DaemonSet 이 롤링 재시작된다 — 이벤트 시간을 피해 적용. NetworkPolicy 매니페스트가 없으면 동작은 그대로다. 막힌 연결은 `nodeAgent.enablePolicyEventLogs` 로 노드 에이전트 로그에 남는다 (로그 위치는 공식 문서 확인 필요, `nodeAgent.networkPolicyAgentLogFileLocation` 으로 바꿀 수 있다) — VPC Flow Logs 에는 보이지 않는다 |
| EBS CSI 드라이버 | `aws-ebs-csi-driver` 애드온 + Pod Identity(`ebs-csi-controller-sa`, `AmazonEBSCSIDriverPolicy`) (#269). 연결은 애드온의 `pod_identity_association` 으로 만든다. PVC 를 쓰는 매니페스트(StorageClass·Prometheus storageSpec)는 이 애드온을 dev·prod 30-cluster 에 apply 한 **뒤** 머지한다 — 먼저 머지하면 PVC 가 Pending 이라 파드가 뜨지 않는다 |
| EKS 애드온 버전 | 버전은 `modules/aws/eks` 의 `addon_versions` 기본값으로 고정한다 (#231). 비워 두면 모듈이 최신 빌드를 골라 30-cluster apply 마다 예상 못 한 롤링 업데이트가 섞인다. 올릴 때: `aws eks describe-addon-versions --addon-name <이름> --kubernetes-version <버전>` 으로 후보 확인 → PR 로 기본값 변경 → dev 서버에서 apply → prod |
| Karpenter 노드 AMI 버전 | EC2NodeClass `amiSelectorTerms` 는 `al2023@v<날짜>` 로 고정한다 (#272) — `@latest` 는 새 AMI 가 나올 때마다 드리프트로 노드가 일괄 교체된다(이벤트 시간 포함). 버전은 `k8s/platform/karpenter/overlays/aws-<env>` 에 환경별로 둔다. 올릴 때: `aws ssm get-parameters-by-path --path /aws/service/eks/optimized-ami/<k8s 버전>/amazon-linux-2023/x86_64/standard/` 로 후보 확인 → dev overlay PR → ArgoCD sync 후 노드 교체·파드 상태 확인 → prod overlay PR(이벤트 시간 피함). system 관리형 노드그룹은 새 AMI 로 자동 교체되지 않고 클러스터 버전을 올릴 때 바뀐다 — 그때 Karpenter 버전도 같은 날짜로 맞춘다 |
| 노드 루트 볼륨 암호화 | system 관리형 노드그룹은 `block_device_mappings` 로 `encrypted = true`(aws/ebs) 를 명시한다 (#231) — 계정 EBS 기본 암호화가 꺼져 있고 공용 계정이라 계정 설정은 바꾸지 않는다. Karpenter 노드는 EC2NodeClass 기본값으로 암호화된다 |
| DR 논리 복제 (ADR-0020) | RDS 파라미터 그룹에 `rds.logical_replication=1`, `shared_preload_libraries` 에 `pg_cron`, `max_slot_wal_keep_size` (모두 재부팅 필요할 수 있음 → 첫 apply 에 포함). sg-rds 에 GCP Cloud SQL 대역 `10.30.0.0/20` 5432 인바운드, GCP PSA 피어링 custom route export. 구독은 이 경로가 열린 뒤 `cdc/subscription.sql` 로 만든다 |
| ElastiCache (ADR-0019) | 원장 반영 Stream 을 담으므로 **Multi-AZ + 자동 장애 조치** 필수, 전송 암호화. 보존 7일분 Stream 을 고려해 메모리 산정 |
| ElastiCache 전송 암호화 전환 (#197) | 기존 리소스는 교체 없이 켠다(Valkey 7.2+). 한 번에 `required` 로 가면 평문으로 붙어 있는 앱이 끊긴다 → ① `transit_encryption_enabled = true` + `transit_encryption_mode = "preferred"` apply (평문·TLS 둘 다) ② 앱 ConfigMap `REDIS_SSL_ENABLED=true`, redis-exporter 주소 `rediss://` (ArgoCD) ③ `transit_encryption_mode = "required"` apply. 환경마다 dev → prod, prod 는 이벤트 시간을 피한다 |

### CI apply 가 실패했을 때 — re-run 하지 않는다 (#237)

GitHub Actions 의 **re-run 은 원래 실행의 커밋으로 다시 돈다.** 그 사이 main 에 Terraform 변경이 들어왔다면, 옛 코드 기준으로 그 리소스를 **삭제**한다 (2026-12-07: 실패했던 12-04 실행을 re-run 해 공용 작업 서버·Secrets Manager 칸이 지워짐).

- terraform-apply 는 실행 커밋의 `infra/terraform` 이 main 최신과 다르면 detect·apply 단계에서 멈춘다 (Terraform 과 무관한 머지 — 이미지 bump 등 — 는 영향 없음)
- 실패했으면 원인을 고친 뒤 **최신 main 으로 다시 실행**한다:

```bash
gh workflow run terraform-apply.yml -R JWDJM/point-infra -f root=<root>   # 예: envs/aws-prod/20-data
```

- 대기 중인 실행이 여러 개일 때도 같다 — 먼저 머지된 Terraform 변경의 실행이 멈추면, 그 변경이 바꾼 root 를 dispatch 로 다시 실행한다

### 30-cluster 를 실행하는 곳 — 팀 공용 작업 서버 (#232)

30-cluster 는 plan 부터 EKS API 에 접속해야 해서 CI 가 아니라 사람이 실행한다 (#116). 특정 노트북(허용 IP)에 묶이지 않도록, **환경마다 VPC 안에 공용 작업 서버**를 둔다 (`modules/aws/ops-workstation`, 10-network 가 만든다).

| 항목 | 내용 |
|---|---|
| 접속 | SSM Session Manager 만 — SSH·Public IP 없음. 접속 기록(누가·언제)은 CloudTrail `StartSession` |
| 권한 | 서버 역할 `point-<env>-ops-terraform` 하나 — CI apply 역할과 같은 `AdministratorAccess` + 같은 deny 가드레일 + 자기 권한 변경 금지. **접속할 수 있는 사람 = apply 할 수 있는 사람** |
| EKS 접근 | private 엔드포인트 (30-cluster 가 서버 SG → 클러스터 SG 443 허용, 서버 역할을 Access Entry 관리자로 추가) |
| 도구 | terraform·kubectl·helm 버전 고정 (모듈 변수) |
| tfvars | Git 에 두지 않는 값(`api_allowed_cidrs`, `admin_principal_arns` 등)은 SSM Parameter Store `/point/<env>/<계층>/tfvars` 에 사람이 등록 (AGENTS §4.1 ③) — `point-tf` 가 실행 때 받아 쓴다 |

**처음 쓰는 사람 — Session Manager 플러그인 설치 (1회).** AWS CLI 만으로는 `start-session` 이 `SessionManagerPlugin is not found` 로 실패한다.

```bash
# WSL·Ubuntu
curl -fsSLo /tmp/session-manager-plugin.deb "https://s3.amazonaws.com/session-manager-downloads/plugin/latest/ubuntu_64bit/session-manager-plugin.deb"
sudo dpkg -i /tmp/session-manager-plugin.deb && session-manager-plugin --version
# macOS: brew install --cask session-manager-plugin
# 설치 없이 급할 때: AWS 콘솔 → EC2 → point-<env>-ops-terraform → 연결 → Session Manager (브라우저 터미널)
```

**최초 1회 (부트스트랩) — 노트북 없이 서버에서.** 서버가 EKS API 에 닿으려면 30-cluster 의 SG 규칙·Access Entry 가 먼저 있어야 한다. 이 3개는 **AWS API 만 쓰는 리소스**라 `-target` 으로 고르면 EKS(쿠버네티스) API 에 접속하지 않고 서버에서 바로 만들 수 있다 (2026-12-07 dev·prod 이 방식으로 적용, #232).

```bash
# 1) 10-network 에 서버 생성 — PR 머지 후 CI (terraform-apply, 환경 승인)
# 2) tfvars 등록 (사람, AGENTS §4.1 ③) — 로컬 terraform.tfvars 를 파일로 넘긴다 (값을 명령줄·셸 기록에 남기지 않는다)
aws ssm put-parameter --name /point/$ENV/30-cluster/tfvars --type SecureString --value file://terraform.tfvars
# 3) 서버에 접속해 AWS 리소스 3개만 — 기대: 3 add (+ KMS 키 관리자 1 change, 아래 참고), destroy 0
point-tf 30-cluster plan -out=tfplan \
  -target=aws_vpc_security_group_ingress_rule.eks_api_from_ops \
  -target=module.eks.module.eks.aws_eks_access_entry.this \
  -target=module.eks.module.eks.aws_eks_access_policy_association.this
cd ~/point-infra/infra/terraform/envs/aws-$POINT_ENV/30-cluster && terraform apply tfplan
# 4) 전체 plan — helm_release(ArgoCD·Loki)가 plan 에 없어야 서버가 EKS 에 닿은 것
point-tf 30-cluster plan
```

**평소 사용**

```bash
# 접속 (팀원 IAM 사용자에 ssm:StartSession 권한 필요). 서버 ID 는 10-network output ops_instance_id
aws ssm start-session --target <ops_instance_id>
# 서버 안: origin/main 기준으로 init 후 실행 — 작업 폴더는 사용자 홈
point-tf 30-cluster plan -out=tfplan
point-tf 30-cluster apply tfplan
aws eks update-kubeconfig --name point-$POINT_ENV-eks   # kubectl 이 필요할 때 (재생성 전 정리 등)
```

- 서버는 상태를 갖지 않는다 — 도구 버전·user-data 를 바꾸면 다시 만들어진다 (작업 폴더는 매번 main 에서 다시 받음)
- 실행 기록은 지금처럼 작업 이슈에 남긴다 (KST·등급·명령·결과, AGENTS §4.1)
- helm 릴리스(`module.argocd`)는 서버 → 클러스터 443 규칙에 의존한다 (`depends_on`) — 재생성·destroy 도 서버에서 순서대로 동작한다 (#239)

**관리 UI 접속 — Grafana·ArgoCD (#206)**

관리 UI 는 ALB 에 노출하지 않는다. 작업 서버에서 `kubectl port-forward` 를 열고, 노트북에서 SSM 포트 포워딩으로 그 포트를 끌어온다 (터널 두 개). 서버 안에서 연 포트는 서버의 localhost 라 노트북 브라우저에서는 바로 열리지 않는다.

```bash
# ① 서버 안 (aws ssm start-session --target <ops_instance_id> 로 접속한 셸) — 열어 둔 채로 둔다
aws eks update-kubeconfig --name point-$POINT_ENV-eks
kubectl -n monitoring port-forward svc/grafana 3000:80        # Grafana
kubectl -n argocd port-forward svc/argocd-server 8080:80      # ArgoCD (다른 셸 세션에서)

# ② 노트북 새 터미널 — 서버의 포트를 노트북 같은 번호로 (UI 마다 하나씩)
aws ssm start-session --target <ops_instance_id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters portNumber=3000,localPortNumber=3000
#   ArgoCD 는 portNumber=8080,localPortNumber=8080

# ③ 노트북 브라우저
#   Grafana http://localhost:3000/grafana/   ArgoCD http://localhost:8080/argocd/
```

- 플러그인·권한은 셸 접속과 같다 (`AWS-StartPortForwardingSession` 은 AWS 기본 문서)
- Grafana 는 로컬 포트 **3000** 으로 연다 — `root_url` 이 `http://localhost:3000/grafana/` 라 다른 포트면 로그인 뒤 3000 으로 이동한다
- dev·prod 를 동시에 볼 때는 ② 의 `localPortNumber` 를 바꾸지 말고 한 번에 한 환경씩 연다 (같은 3000 을 쓰기 때문)
- 로그인 정보: Grafana `point-<env>/grafana` (#210), ArgoCD `admin` + 팀이 공유한 비밀번호 (#381, `k8s/platform/argocd/README.md`)

**허용 IP 추가·삭제 (`alb_ingress_cidrs`, `api_allowed_cidrs`) (#206)**

Gateway ALB(sg-alb) 와 EKS API 허용 IP 는 Git 이 아니라 tfvars 파라미터에 있다. 코드 변경·PR 없이 파라미터 수정 + 30-cluster apply 로 끝난다 (사람만, AGENTS §4.1 ③·⑤(2) — 실행 전 계획, 실행 후 결과를 작업 이슈에 남긴다. IP 값은 이슈에 쓰지 않는다).

```bash
# 1) 파라미터 /point/<env>/30-cluster/tfvars 수정 — 값은 terraform.tfvars 파일 전체다 (IP 하나짜리 파라미터가 아니다)
#    콘솔(Systems Manager → Parameter Store → 편집) 또는 고친 파일로 덮어쓰기. dev·prod 는 파라미터가 따로다
aws ssm put-parameter --name /point/$ENV/30-cluster/tfvars --type SecureString --overwrite --value file://terraform.tfvars
# 2) 환경마다 그 환경의 작업 서버에서 — plan 은 반드시 point-tf 로
point-tf 30-cluster plan -out=tfplan
point-tf 30-cluster apply tfplan
```

- **`terraform plan` 을 직접 실행하지 않는다.** 서버의 `terraform.tfvars` 는 마지막 `point-tf` 실행 때 받은 사본이다 — 직접 실행하면 파라미터를 고쳐도 예전 값으로 계산해 `No changes` 가 나온다
- 기대하는 plan: IP 하나에 sg-alb 규칙 2개 add (`alb_http`·`alb_https`), destroy 0. `module.observability` IAM 4개 change 가 함께 보이는 것은 아래 표의 마지막 줄 — apply 결과는 `2 added, 0 changed` (2026-12-07 dev)
- `alb_https_ingress_cidrs` 를 따로 넣은 환경은 443 이 그 목록만 따른다 → 거기에도 넣는다. `alb_http` 1개만 add 로 나오면 이 경우다 (80 만 열리고 443 은 계속 안 열린다)
- `alb_ingress_cidrs` 에 `0.0.0.0/0` 은 넣을 수 없다 (변수 validation). 443 공개는 `alb_https_ingress_cidrs` 로만 (network-design §4)
- ALB 는 그대로라 DNS(`global/aws/dns`)·WAF(`global/aws/waf`) 재실행은 필요 없다
- 확인: 추가한 IP 에서 `https://<도메인>/api/health` 200 (관리 UI 는 ALB 에 없다 — 위 "관리 UI 접속")

**plan 을 볼 때 주의할 것**

| 보이는 것 | 원인 | 할 일 |
|---|---|---|
| `helm_release.argocd`·`root_app`·`apps_app`·`loki_app` 이 **create** | 실행한 곳이 EKS API 에 닿지 못해 helm provider 가 릴리스를 "없다" 고 판단 (예: 노트북 공인 IP 가 `api_allowed_cidrs` 밖) | **apply 금지.** 서버에서 다시 plan |
| KMS 키 정책 `KeyAdministration` principal 변경 | (#231 전) eks 모듈이 키 관리자를 **apply 실행자**로 넣었다 | #231 부터 `kms_key_administrators = admin_principal_arns`(사람 + 서버 역할)로 고정 — 다시 보이면 관리자 목록(tfvars·서버 역할)이 바뀐 것 |
| `aws_eks_addon` 의 `addon_version` 변경 | #231 부터 버전을 `modules/aws/eks` 변수 `addon_versions` 로 고정 — PR 로 올린 경우에만 나와야 한다 | 노드 롤링 교체 — dev 먼저, prod 는 이벤트 시간을 피해서. 올리는 법은 아래 "EKS 애드온 버전 올리기" |
| `module.observability` IAM 정책·역할 update + data `will be read during apply` | `depends_on` 앞(module.eks 등)에 변경이 남아 있어 계산이 apply 로 밀림 — 실제 정책 내용은 같다 | 앞의 변경을 apply 하면 사라진다 |

### 부하 발생기 — EC2 에서 k6 실행 (#375)

PC 한 대는 약 2,000 RPS 가 한계다 (2026-12-10). 5천~2만 RPS 는 VPC 안 EC2 에서 k6 를 돌린다 (`modules/aws/load-generator`, prod 10-network).

| 항목 | 내용 |
|---|---|
| 대수 · 사양 | `instance_count`(평소 0) × `c7i.4xlarge` (16 vCPU, 1대에 약 1만 RPS), AZ 2개에 번갈아 |
| 접속 | SSM Session Manager 만 (인바운드 0). 역할은 `AmazonSSMManagedInstanceCore` 만 — AWS 리소스를 바꿀 수 없다 |
| 출발 IP | NAT EIP (AZ 별). ALB 는 허용 IP 만 받으므로 `alb_ingress_cidrs` 에 추가해야 한다 |
| 도구 | k6 고정 버전, git, jq. `TZ=Asia/Seoul` |

```bash
# 1) 켜기 — envs/aws-prod/10-network/main.tf 의 instance_count 를 2 로 바꾸는 PR → CI apply (환경 승인)
# 2) 허용 IP (사람, AGENTS §4.1 ③·⑤(2)) — prod 작업 서버에서. IP 값은 이슈에 쓰지 않는다
point-tf 10-network output -json nat_public_ips          # NAT EIP 목록
#    → Parameter Store /point/prod/30-cluster/tfvars 의 alb_ingress_cidrs 에 <EIP>/32 추가 (위 "허용 IP 추가·삭제")
point-tf 30-cluster plan -out=tfplan && point-tf 30-cluster apply tfplan
# 3) 접속 — 대상 ID 는 10-network output load_generator_instance_ids
aws ssm start-session --target <instance-id>
bash -l
git clone "$POINT_REPO_URL" && cd point-infra/load-test/k6   # 시나리오·명령은 load-test/k6/README.md
# 4) 끄기 — instance_count 0 PR, 허용 IP 에서 NAT EIP 제거 (2 와 같은 절차)
```

- WAF `rate-limit-per-ip`(IP 당 5분 2,000건)는 **부하 테스트 동안 count 모드여야 한다** — 평소에는 block(#407)이라 NAT EIP 몇 개로 나가는 부하가 막힌다. 테스트 전에 `global/aws/waf/locals.tf` prod `rule_actions.rate_limit` 을 `"count"` 로 바꾸는 PR → apply, 끝나면 `"block"` 으로 되돌린다
- NAT EIP 를 허용하면 VPC 안의 모든 것(EKS 파드 포함)이 NAT 를 거쳐 ALB 에 닿는다 — 테스트 기간에만
- 여러 대에서 동시에 시작할 때: `sleep $(( $(date -d '13:20' +%s) - $(date +%s) )) && k6 run ...` (서버 TZ 가 KST)

### 30-cluster 재생성 (destroy → apply)

10·20 은 그대로 두고 클러스터만 다시 만든다. 사람이 공용 작업 서버에서 실행한다 (아래 절, #232 · AGENTS §4.1 ⑤(2) — destroy 전 정리도 이 절의 명령만, #180). 실행 기록은 작업 이슈에 남긴다. 2026-12-03 aws-dev 에서 검증 (#178).

**destroy 전 — 클러스터 안 리소스가 만든 AWS 리소스부터 지운다.** ALB·LBC 보안 그룹은 LBC 가, 노드는 Karpenter 가 만들어 Terraform state 에 없다. 남기면 destroy 가 VPC 쪽에서 멈추거나 고아 리소스가 된다. Application 이 모두 `selfHeal: true` 라 auto-sync 부터 끈다 — 안 끄면 지운 것을 ArgoCD 가 다시 만든다.

```bash
ENV=dev; CTX=point-$ENV
# 1) auto-sync 끄기 — root 가 꺼지면 자식 Application 을 되돌리지 않는다
for a in root-aws-$ENV apps-aws-$ENV karpenter-nodepools; do
  kubectl --context $CTX -n argocd patch application $a --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
done
# 2) Gateway 삭제 → LBC 가 ALB·보안 그룹·Target Group 을 지운다
kubectl --context $CTX -n point delete gateway point
# 3) NodePool 삭제 → Karpenter 가 노드를 정리한다
kubectl --context $CTX delete nodepools --all
# 4) 확인 — 모두 비어야 다음 단계
kubectl --context $CTX get nodeclaims                                    # No resources found
aws elbv2 describe-load-balancers --query "LoadBalancers[?LoadBalancerName=='point-$ENV-alb'].LoadBalancerName" --output text   # 빈 출력
aws ec2 describe-security-groups --filters Name=tag-key,Values=elbv2.k8s.aws/cluster --query "SecurityGroups[?contains(GroupName,'k8s-')].GroupName" --output text   # 빈 출력
# 5) destroy — plan 에 30-cluster 리소스만 있는지(RDS·VPC 없음) 확인 후 apply
cd infra/terraform/envs/aws-$ENV/30-cluster && terraform plan -destroy -out=destroy.tfplan && terraform apply destroy.tfplan
```

**apply 후**

```bash
terraform plan -out=tfplan   # 생성만 (0 to change, 0 to destroy)
terraform apply tfplan
# 새 클러스터는 엔드포인트·인증서가 바뀐다 → 사람의 kubeconfig 갱신 (ArgoCD·Terraform 은 kubeconfig 를 쓰지 않는다)
aws eks update-kubeconfig --region ap-northeast-2 --name point-$ENV-eks --alias point-$ENV
# 새 ALB 는 DNS 이름이 바뀐다 → Route 53 레코드 갱신 (CI, terraform-apply 환경 승인 필요, #183)
gh workflow run terraform-apply.yml -R JWDJM/point-infra -f root=global/aws/dns
# 새 ALB 에는 WAF 가 붙어 있지 않다 → Web ACL 다시 연결 (CI, 같은 승인, #209)
#   먼저 Gateway ALB 가 생겼는지 확인한다 (ArgoCD 가 Gateway 를 만든 뒤 LBC 가 만든다). 없으면 prod 는 plan 이 실패하고, dev 는 연결 없이 끝난다
kubectl -n point get gateway point -o jsonpath='{.status.addresses[0].value}'   # ALB DNS 이름이 나와야 한다
gh workflow run terraform-apply.yml -R JWDJM/point-infra -f root=global/aws/waf
#   실행 후 apply 로그의 output web_acls 에서 해당 환경 associated = true 확인
```

- 사람 손 없이 Application 전부 Synced/Healthy 가 된다 (ExternalSecret sync-wave -1, #166). 첫 sync 에서 CRD 미설치, HPA 메트릭 없음(새 Pod 의 CPU 메트릭이 생기기 전 약 1분 동안 ArgoCD 가 HPA 를 Degraded 로 본다, #182) 으로 `apps-aws-<env>` 가 몇 번 실패해도 Application retry 가 다시 시도한다 — 2026-12-03 기준 EKS 생성 약 9분, 전체 Healthy 까지 약 28분
- 확인: `kubectl -n argocd get applications` 전부 Synced/Healthy, `http://<ALB 또는 도메인>/api/health` 200
- Secret 값(Secrets Manager)·DB 앱 계정(`app-roles.sql`)은 클러스터 밖(20-data)에 있어 다시 할 필요 없다

## 6. 비용 안전장치

- aws-dev 는 상시 운영한다 (ADR-0028). 비용은 사양으로 줄인다 — 노드 풀 system + general, 레플리카 1, 모니터링 축소 (#152). prod 는 삭제 보호 (ADR-0023)
- AWS Budgets / GCP Budget 알림: 월 예산 50%, 80%, 100%
