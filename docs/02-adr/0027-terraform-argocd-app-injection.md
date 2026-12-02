# ADR-0027: Terraform 이 만드는 ArgoCD Application 은 클라우드 값 주입이 필요한 것만
- 상태: **Accepted** (승인: 2026-12-02 KST, #123 — 이미 구현된 #100·#115·#122 를 기준으로 정리, 첫 적용 #142). ADR-0009 는 `Superseded by ADR-0027` (대체 범위는 아래 "대체" 줄)
- 날짜: 2026-12-02 KST
- 대체: ADR-0009 의 "클러스터 부트스트랩" 행 (나머지 행 — 클라우드 리소스는 Terraform, 플랫폼 애드온·앱은 ArgoCD(Git) — 은 그대로)
- 관련: ADR-0009 (Terraform / ArgoCD 역할 분리), ADR-0010 (DR 독립성), #100 (ECR 주소 주입), #115 (Loki Application), #122 (AR 주소 주입), #116 (30-cluster 로컬 apply 예외)
- 논의: #123

## 맥락
- ADR-0009 는 클러스터 부트스트랩을 **"ArgoCD 설치 + root Application 1개만"** 으로 정했다. 나머지는 root 아래 Git 이 채운다.
- 실제로는 Terraform 이 root 말고도 Application 을 만든다. 이유는 모두 같다 — **Git 에 쓸 수 없는 클라우드 값**을 Application 에 넣어야 한다.

  | Application | 만드는 곳 | 넣는 값 | 근거 |
  |---|---|---|---|
  | `root-aws-<env>` / `root-gcp-dr` | `modules/{aws,gcp}/argocd-bootstrap` | 없음 (ADR-0009 그대로) | #93 |
  | `apps-aws-<env>` | `modules/aws/argocd-bootstrap` | ECR 주소의 계정 ID (`kustomize.images`) | #100 |
  | `loki` | `modules/aws/observability` | S3 버킷 이름(계정 ID 포함) | #115 |
  | `apps-gcp-dr` | `modules/gcp/argocd-bootstrap` | Artifact Registry 주소의 프로젝트 ID (`kustomize.images`) | #122 |

- 레포가 Public 이고, 팀 규칙(AGENTS §4)이 계정 ID 를 코드·설정·커밋에 쓰는 것을 금지한다. 그래서 값은 apply 시점에 Terraform 이 읽어서(`aws_caller_identity`, `project_id`) 넣는다.
- 문서(ADR-0009)와 코드가 달라서, 다음 Application 을 어디서 만들지 판단할 기준이 없다.

## 결정
**Terraform 은 ArgoCD 설치와 root Application 에 더해, 아래 세 조건을 모두 만족하는 Application 만 만든다. 그 밖의 Application 은 모두 root 아래 Git(`k8s/argocd/<클러스터>/`)에 둔다.**

1. **Git 에 쓸 수 없는 클라우드 값이 필요하다** — 계정 ID, 프로젝트 ID, 그 값이 들어간 리소스 이름·주소·ARN 등. 환경 이름처럼 Git 에 써도 되는 값은 해당하지 않는다.
2. **Terraform 은 그 값만 넣는다** — Application spec 의 주입 칸(`kustomize.images`, Helm `valuesObject`·`parameters` 등)에만 넣고, 매니페스트·Helm values 파일 본문은 Git 에 둔다 (`path`, multi-source `$values` 로 참조).
3. **만드는 모듈 README 의 표에 적는다** — Application 이름, 넣는 값, 이유. 이 ADR 의 맥락 표와 같은 형식.

ADR-0009 의 DR 성질은 유지된다: **DR 때 Terraform 은 클러스터 + ArgoCD(+ 위 조건의 Application)만 만들고, 나머지는 Git 이 채운다.**

### 다시 검토할 조건
아래 중 하나가 생기면 "대안 B (root 에 값을 넘기고 하위 Application 은 Git)"로 바꿀지 다시 논의한다.
- root 를 뺀 Terraform 생성 Application 이 클러스터당 3개를 넘는다
- 이 Application 들의 설정(sync 정책, 경로 등)을 바꾸려고 30-cluster 로컬 apply(#116)를 하는 일이 잦아진다

## 고려한 대안

| 대안 | 장점 | 단점 | 기각 이유 |
|---|---|---|---|
| **A. 기준을 정해 지금 구조를 인정 (이 ADR)** | 코드 변경 없음. prod 에서 동작 확인됨 (#100, #121). 기준이 생겨 다음 판단이 쉽다 | Application 설정 변경에 Terraform apply 가 필요 (AWS 30-cluster 는 사람이 로컬에서) | — (채택) |
| B. root 에 값을 넘기고 하위 Application 은 Git | ADR-0009 원문(root 1개)과 맞다. Application 설정 변경이 Git PR 로 끝난다 | `k8s/argocd/<클러스터>` 를 Helm 차트로 바꿔야 함. prod 에서 Application 소유를 Terraform → Git 으로 옮기는 작업 (finalizer 가 없어 파드는 지워지지 않지만 순서 관리 필요) | 지금은 Application 설정을 바꿀 일이 드물어 옮기는 비용이 더 크다. 위 "다시 검토할 조건" 에서 재논의 |
| C. 계정·프로젝트 ID 를 Git 에 쓴다 | 주입이 필요 없어 모든 Application 을 Git 에 둘 수 있다 | Public 레포에 계정 ID 노출. 팀 규칙(AGENTS §4) 변경 필요 | 보안 규칙을 바꾸는 결정이라 이 논의 범위를 넘는다 |
| D. ApplicationSet cluster generator (클러스터 Secret 의 라벨·annotation 에 값을 두고 템플릿) | Application 은 Git 의 ApplicationSet 이 만든다 | Terraform 이 클러스터 Secret 을 만들어야 해서 K8s 리소스 관리가 남는다. 구성 요소(ApplicationSet)가 늘어난다 | B 보다 복잡하고 경계가 더 분명해지지도 않는다 |
| E. ADR-0009 를 그대로 두고 지금 구조 유지 | 할 일 없음 | 문서와 코드가 계속 다르다. 다음 Application 을 어디 둘지 기준이 없다 | #123 의 문제를 해결하지 못한다 |

## 결과
- (+) 코드 변경 없이 문서와 구현이 맞춰진다. 새 Application(예: #142 의 external-secrets)을 어디 둘지 기준이 생긴다 — 클라우드 값 주입이 필요 없으면 Git.
- (+) 계정·프로젝트 ID 는 계속 Git 에 들어가지 않는다.
- (−) 위 조건의 Application 은 설정을 바꿀 때 Terraform apply 가 필요하다. AWS 는 30-cluster 로컬 apply(사람만, #116), GCP 는 DR 때 dr-failover.
- (−) 이 Application 을 kubectl 로 직접 고치면 Terraform 이 바로 알아차리지 못할 수 있다 (helm_release 가 실제 객체 변경을 감지하는 범위는 공식 문서 확인 필요). 직접 수정하지 않는다.

### 후속 과제
- ~~ADR-0009 상태를 `Superseded by ADR-0027` 로 변경, `docs/02-adr/README.md` 표 갱신~~ — 승인 PR 에서 완료 (2026-12-02 KST)
- 모듈 README 에 결정 3번의 표 추가·확인: `modules/aws/argocd-bootstrap`(있음), `modules/aws/observability`(있음), `modules/gcp/argocd-bootstrap`(없음 → 추가)
