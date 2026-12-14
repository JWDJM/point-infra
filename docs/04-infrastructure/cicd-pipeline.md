# CI/CD 파이프라인

## 1. 전체 흐름 (멀티 레포)

```
 point-backend                         point-infra (GitOps 원천)                 클러스터
 ─────────────                         ─────────────────────────                 ────────
 PR ─▶ CI: test·ArchUnit·build
 merge ─▶ 이미지 빌드 → Trivy
        → ECR + Artifact Registry 이중 푸시 (dev-sha-<커밋>)
        → point-infra 에 "dev bump PR" 자동 생성 ─▶ PR 리뷰·머지 ─▶ ArgoCD 동기화 (overlays/aws-dev)
 promote(수동) ─▶ 같은 이미지에 prod-sha-<커밋> 태그 추가 (재빌드 없음)
        → point-infra 에 "prod bump PR" 생성 ─▶ PR 리뷰·머지(= prod 배포 승인) ─▶ ArgoCD 동기화
                                                  (overlays/aws-prod, overlays/gcp-dr)

 point-frontend
 ─────────────
 PR ─▶ CI: lint·typecheck·test·build
 merge ─▶ web 이미지 빌드(nginx) → ECR + Artifact Registry 이중 푸시
        → dev bump PR / promote → prod bump PR (backend 와 같은 방식)   (web 파드, Gateway 가 / 를 라우팅)

 point-infra
 ───────────
 PR(infra/**) ─▶ fmt·tflint·checkov·plan(코멘트) ─▶ merge ─▶ apply (environment 승인)
 manual ─▶ dr-failover.yml (dr-production 승인)
```

- **배포의 단일 창구는 point-infra.** 앱 레포는 이미지만 만들고, "무엇을 어디에 배포할지"는 항상 infra 레포 PR로 기록된다 → 감사 추적 + 롤백 = `git revert`.
- 태그 bump PR 생성: GitHub App `point-infra-bot`(point-infra 에만 설치, Contents·Pull requests Read & write) 사용. 앱 레포에 `vars.INFRA_BOT_APP_ID`, `secrets.INFRA_BOT_PRIVATE_KEY` (#84)
  - **이미지 태그로 환경 구분 (#126)** — 저장소는 dev·prod 공용(ADR-0023), 같은 digest 에 환경 태그를 덧붙인다

    | 시점 | 태그 | bump 대상 overlay |
    |---|---|---|
    | main 머지 (`ci.yml` build-push·bump-infra) | `dev-sha-<커밋7자리>` | `aws-dev` |
    | prod 승격 (앱 레포 `promote.yml`, workflow_dispatch, 입력: `dev-sha-*` 태그) | 같은 이미지에 `prod-sha-<커밋7자리>` 추가 (`docker buildx imagetools create`, 재빌드 없음) | `aws-prod`, `gcp-dr`(event-service 제외) |

    - 저장소가 IMMUTABLE 이라 `prod-latest` 같은 이동 태그는 쓰지 않는다
    - 승격은 **태그를 먼저 붙이고 PR 을 만든다** — PR 머지(→ ArgoCD) 때 이미지가 이미 있어야 한다. 승격을 앱 레포에서 하는 이유도 같다 (ECR push 역할 `gha-ecr-push` 가 앱 레포만 신뢰)
    - ECR 수명주기: 1) `prod-` 태그 최근 20개 2) 전체 최근 30개 — 높은 우선순위 규칙에 걸린 이미지는 낮은 규칙이 만료시키지 못해 prod 이미지는 dev 빌드에 밀려나지 않는다
    - 이전 `sha-<커밋>` 태그(2026-12-01~02)는 더 만들지 않는다. 남은 이미지는 수명주기로 정리된다
  - 대상: 실제로 push 한 레지스트리의 overlay 만 — ECR → 위 표의 aws overlay, Artifact Registry → `overlays/gcp-dr`. 없는 태그를 가리키지 않게
  - 방법: 앱 레포 워크플로가 point-infra 를 checkout 해 `scripts/ci/open-bump-pr.sh <app> <태그> <overlay>=<이미지,...>` 실행 → 내부에서 `scripts/ci/set-image-tag.py` 로 `newTag` 줄만 바꾼다 (yq·`kustomize edit` 는 주석·서식을 다시 써서 diff 가 커지고, `kustomize edit` 는 `ACCOUNT_ID` 자리표시자 `newName` 까지 다시 쓴다)
  - 브랜치 `bot/bump-<backend|frontend>-<태그>`, 제목 `chore(k8s): <앱> 이미지 태그를 <태그> 로`. 같은 앱·같은 환경(dev-/prod-)의 이전 열린 bump PR 은 대체 코멘트 후 닫는다
  - **머지 = 배포 승인.** 사람이 리뷰·머지하면 ArgoCD 가 동기화한다

## 2. 워크플로 목록

| 레포 | 파일 | 트리거 | 내용 |
|---|---|---|---|
| backend | `ci.yml` | PR, push main | Gradle test, ArchUnit, 이미지 빌드·스캔·이중 푸시, infra 태그 bump PR |
| frontend | `ci.yml` | PR, push main | lint, typecheck, test, web 이미지 빌드·이중 푸시, infra 태그 bump PR |
| infra | `terraform-plan.yml` | PR (infra/terraform/**) | 바뀐 root 만 골라(`modules/aws/**` → AWS root 전체, `envs/<root>/**` → 그 root. AWS 환경 root 는 `vars.TF_ACTIVE_ENVS` 에 있는 환경만) fmt, validate, tflint, checkov, plan → PR 코멘트 (ADR-0023). 코멘트는 root 마다 하나로 새 push 때 고치고, 리소스 주소·동작(추가·변경·교체·삭제)만 남기며 계정 ID·ARN 은 가린다 — Public 레포 (`scripts/ci/plan-comment.sh`, #203). fork PR 은 건너뛴다. 30-cluster 는 원격 plan 없이 validate 까지 (#116). GCP 는 `envs/gcp-dr-standby` 만 원격 plan(`gha-tf-plan-gcp`, WIF, `vars.GCP_TF_ENABLED`), gcp-dr-compute 는 validate 까지 (#147). `envs/shared-vpn`(`modules/shared/**` 포함)은 AWS OIDC·GCP WIF 를 한 job 에서 받아 원격 plan — `TF_PLAN_ENABLED`·`GCP_TF_ENABLED` 둘 다 켜져 있을 때만 (#296) |
| infra | `terraform-apply.yml` | push main (infra/terraform/**), 수동(root 선택) | 바뀐 AWS root 를 순서대로(global → dev 10·20 → prod 10·20, `vars.TF_ACTIVE_ENVS` 에 있는 환경만) plan(`gha-terraform-plan`) → `terraform-apply` environment 승인 → apply(`gha-terraform-apply`). `vars.TF_APPLY_ENABLED` 일 때만. **30-cluster 는 제외** — runner IP 가 EKS API 허용 목록 밖이라 승인된 사람이 로컬 plan·apply (AGENTS §4 예외, #116). GCP `envs/gcp-dr-standby` 는 별도 job: plan(`gha-tf-plan-gcp`) → 같은 environment 승인 → apply(`gha-tf-apply-gcp`), `vars.GCP_TF_ENABLED` 일 때만 (#147). `envs/shared-vpn` 은 shared job: 한 job 에서 AWS·GCP 역할을 함께 가장해 plan → 같은 environment 승인 → apply, AWS·GCP apply job 뒤에 실행(skip 이면 진행, 실패면 멈춤). `GCP_TF_ENABLED` 이고 `TF_ACTIVE_ENVS` 에 prod 가 있을 때만 (#296). gcp-dr-compute 는 dr-failover.yml **실행 커밋의 `infra/terraform` 이 main 최신과 다르면 detect·apply 에서 멈춘다** — 실패한 실행은 re-run 하지 말고 `gh workflow run terraform-apply.yml -f root=<root>` 로 최신 main 에서 다시 실행 (`scripts/ci/assert-terraform-current.sh`, #237) |
| infra | `drift-detect.yml` | 주 1회 cron(월 09:00 KST) + 수동 | `terraform-apply.yml` 과 같은 root(AWS global·`TF_ACTIVE_ENVS` 의 10·20, `GCP_TF_ENABLED` 면 gcp-dr-standby)를 `plan -detailed-exitcode` → drift 면 `[drift]` 이슈 생성(열려 있으면 댓글), plan 실패 root 도 이슈에 적고 워크플로 실패. 읽기 역할(gha-terraform-plan, gha-tf-plan-gcp) 재사용, 리소스 주소·동작만 쓰고 계정 ID·ARN 가림 (`scripts/ci/drift-detect.sh`, #202). **30-cluster 는 제외** — CI 가 EKS API 에 닿지 않는다(#116), 사람이 로컬 plan 으로 확인 |
| infra | `dr-failover.yml` | workflow_dispatch | DR 전환 (승인 필수) |
| infra | `dr-failback.yml` | workflow_dispatch | AWS 복귀 — job 4개(① 점검 → ② 복귀 → ③ 복제 재구성 → ④ 정리) 각각 `dr-production` 승인. DB 단계는 SSM → 작업 서버 (ADR-0031) |

## 3. 인증 (Access Key 0개)

| 대상 | 방식 |
|---|---|
| AWS | GitHub OIDC → IAM Role (`sts:AssumeRoleWithWebIdentity`, repo/branch 조건) |
| GCP | GitHub OIDC → Workload Identity Federation → Service Account |

## 4. GitOps 구조

```
k8s/argocd/
├── aws-dev/      # EKS(point-dev-eks) root → karpenter·NodePool·LBC·ESO·KEDA (ADR-0023)
├── aws-prod/     # EKS(point-prod-eks) root → 같은 플랫폼, 이벤트 시간 Sync Window
└── gcp-dr/       # GKE root (Terraform argocd-bootstrap 이 등록). 앱은 apps-gcp-dr(Terraform) → user-service·point-command·point-query·web (+ db-migration Job) + maintenance
```
- 앱 Application `apps-aws-<env>`(→ 래퍼 `overlays/aws-<env>-ecr` → `overlays/aws-<env>`)은 Git 이 아니라 Terraform 30-cluster(argocd-bootstrap)가 만든다. overlay 이미지 주소의 `ACCOUNT_ID` 자리표시자를 `kustomize.images` 로 실제 ECR 주소로 덮어쓰기 위해서다 — Public 레포라 계정 ID 를 커밋하지 않는다. 태그(`newTag`)는 CI 봇이 Git 에 커밋한 값을 그대로 쓴다 — overlay 에 직접 덮어쓰면 태그가 지워지므로 래퍼에서 주소만 바꾼다 (#100)
- gcp-dr 도 같은 방식이다: 앱 Application `apps-gcp-dr`(→ 래퍼 `overlays/gcp-dr-ar` → `overlays/gcp-dr`)은 Terraform gcp-dr-compute(`modules/gcp/argocd-bootstrap`)가 만들고, `PROJECT_ID` 자리표시자를 `project_id` 로 만든 Artifact Registry 주소로 덮어쓴다. 태그는 promote 의 prod bump PR 이 넣은 `prod-sha-*` (#122)
- 컨트롤러 Helm values 는 `k8s/platform/<컨트롤러>/values*.yaml` 을 multi-source `$values` 로 참조한다 (환경 공통 + `values-aws-<env>.yaml`). 모두 system 노드그룹에 고정 (ADR-0022)
- AWS: `user-service`, `point-command`, `point-query`, `event-service`, `web` 생성 + Gateway(ALB). ExternalSecret 은 wave -1 — Ready(Secret 생성)여야 다음 wave 로 넘어가므로 db-migration Job·ScaledObject 가 Secret 없이 만들어지지 않는다 (#166). Gateway 가 참조하는 LoadBalancerConfiguration 도 wave -1 — 같은 wave 면 LBC webhook 이 Gateway 를 거부한다 (#181). DB 를 쓰는 서비스는 `db-migration` Job(sync-wave 0) 성공 후 wave 1 (대상이 wave 1 인 point-query HPA 도 wave 1 — 먼저 만들면 대상이 없어 sync 가 멈춘다, #103)
- GCP-DR: `user-service`, `point-command`(Stream consumer 끔), `point-query`, `web` 생성 + `maintenance` (이벤트 경로 503) → **선택적 복구가 Git에 선언됨**

## 5. 배포 전략

| 서비스 | 전략 | 이유 |
|---|---|---|
| user-service·point-command·point-query | Rolling Update (maxUnavailable 0) | 단순, 무중단 |
| event-service | Rolling Update + **이벤트 시간대 배포 금지 (Sync Window)** | 피크 중 변경 리스크 제거 |
| (확장) | Argo Rollouts Canary | Phase 6 선택 과제 |
