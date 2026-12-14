# DR Runbook — Failover / Failback

> **목적:** 장애 발생 시 담당자가 이 문서만으로 DR 전환(Failover)과 원복(Failback)을 수행할 수 있도록 절차·판정 기준·이상 시 조치를 정의한다.
> **사용 방법:** 위에서 아래 순서로 수행한다. 명령은 그대로 복사하여 실행하며, `<...>` 는 실행 시점에 채우는 값이다 (커밋·이슈·Slack 에 기재하지 않는다).
> **단계 구성:** 각 단계는 **실행 → 정상 기준 → 이상 시 조치** 로 구성한다. 결과가 정상 기준과 다르면 다음 단계로 진행하지 않고 "이상 시 조치" 를 따른다.
> **시간 기준:** 모든 시각은 KST. 소요 시간은 별도 표기가 없으면 2026-12-11 전체 훈련(FIS 리전 장애 재현, #279) 실측값이다.
> **설계 근거:** 부록 A 에 정리한다. 장애 대응 중에는 참조하지 않아도 된다.

## 0. 개요 · 사전 준비 · 정기 점검

### 0-1. 구성 요약

```
평시   사용자 → alliwant.store → AWS (ALB → EKS → RDS)
                                  │ 논리 복제 (VPN, 지연 1초 내외)
                                  ▼
                        GCP standby: Cloud SQL (구독자), Static IP, 대시보드·알림   ← 상시 운영
장애   사용자 → alliwant.store → GCP (Global LB + Cloud Armor → GKE → Cloud SQL)   ← 장애 시 생성
```

- **DR 방식:** Pilot Light. 평시 GCP 에는 DB(Cloud SQL)·고정 IP 등 최소 구성만 운영하고, 서버(GKE)는 장애 시 생성한다 (생성 소요 약 7분).
- **복구 범위:** 로그인 · 잔액 조회 · 내역 조회 · 포인트 사용. 출석·퀴즈 이벤트는 DR 기간 중 점검 상태(503)로 운영한다 (ADR-0004).
- **목표 및 실측:**

| 항목 | 목표 | 실측 |
|---|---|---|
| RTO (승인 → GCP 서비스 정상) | 30분 이내 | 약 13분 (2026-12-10) ~ 15분 (2026-12-11) |
| RPO (유실 데이터 시간 폭) | 5초 이내 | 약 1초 (복제 지연 0.67~0.91초, 부하 없음) |
| Failback 사용자 쓰기 중단 | — | 15~20분 (예상, 미실측, §5-1) |

### 0-2. 용어 정의

| 용어 | 정의 |
|---|---|
| Failover | 서비스를 AWS 에서 GCP 로 전환하는 절차 (§2) |
| Failback | 장애 종료 후 서비스를 GCP 에서 AWS 로 원복하는 절차. 실제 장애 후에는 §5-1(GCP 데이터 이관), 훈련 후에는 §5-2(GCP 데이터 폐기) |
| RTO / RPO | 복구 소요 시간 / 유실 데이터의 시간 폭 |
| standby / compute | GCP 상시 구성(`envs/gcp-dr-standby`) / 장애 시 생성 구성(`envs/gcp-dr-compute` — GKE·ArgoCD) |
| 구독(subscription) · 슬롯(slot) | 구독은 Cloud SQL 이 RDS 의 변경을 수신하는 연결(`dr_subscription`), 슬롯은 RDS 측 수신 위치 기록. 슬롯이 남아 있으나 읽히지 않으면 RDS 디스크에 WAL 이 누적된다 |
| 역방향 복제 | Failback 기간에만 구성하는 Cloud SQL → RDS 복제 (§5-1) |
| 승격(promote) | Cloud SQL 을 복제 수신 DB 에서 쓰기 가능한 주 DB 로 전환하는 작업 |
| DNS 전환 플래그 | GCS 객체 `dr-flag` (값 `aws` / `gcp`). Route 53 이 이 값에 따라 트래픽 대상을 결정한다 (§4) |
| 점검 페이지 | AWS·GCP 가 모두 응답하지 않을 때 제공하는 "서비스 점검 중" 화면 (GCS + GCP LB, ADR-0030). 현재 구축 완료, DNS 미연결 (§4) |
| IC | Incident Commander, 장애 대응 총괄 (§1-1) |
| 등급 ①~⑦ | AGENTS.md §4.1 운영 작업 등급. ③ 은 이슈에 **사전 계획** 댓글을 먼저 등록한다 |

### 0-3. 사전 준비 사항

장애 발생 후에는 권한 요청·도구 설치가 지연되므로, 아래 항목은 평시에 완료한다.

| 항목 | 확인 방법 | 미비 시 조치 |
|---|---|---|
| GitHub `JWDJM` 조직 멤버 + **`dr-production` 환경 Reviewer** (승인자) | 레포 Settings → Environments → dr-production | 관리자에게 요청 |
| GCP 프로젝트 권한 (GKE·Cloud SQL·Monitoring 조회, GKE 접속) | `gcloud projects list` 에 DR 프로젝트가 표시됨 | 프로젝트 관리자에게 IAM 요청 |
| Cloud SQL 관리자 계정(`postgres`) 비밀번호 | 팀 비밀번호 보관 위치 (**확인 필요** — 레포에 보관하지 않는다) | 구독 해제(§2-3) 불가 → 승격이 20분 후 실패 |
| 도구 설치 | 아래 명령이 모두 버전을 출력 | 설치 |
| 본 문서 PDF 사본 (GitHub 접근 불가 대비) | 담당자별 PC 보관 | — |

```bash
# 도구 — Windows 는 Git Bash 에서 실행 (scripts/dr/*.sh 는 bash 스크립트)
gcloud --version                  # Google Cloud CLI
gke-gcloud-auth-plugin --version  # 미설치 시: gcloud components install gke-gcloud-auth-plugin
kubectl version --client
gh --version                      # GitHub CLI (gh auth login)
git clone https://github.com/JWDJM/point-infra.git   # 이미 있으면 git pull

# 로그인 (최초 1회)
gcloud auth login
gcloud config set project <GCP 프로젝트 ID>    # 값: GitHub 레포 Variables 의 GCP_PROJECT_ID
```

**접속 확인 (월 1회 §0-5 점검 시 함께 수행):**

```bash
gcloud sql instances list --format="table(name,state)"      # point-dr-pg  RUNNABLE
gcloud compute addresses list --global --format="table(name,status)"   # dr-ingress-ip
gcloud container clusters list                               # 평시에는 결과 없음이 정상
```

### 0-4. 모니터링 위치

| 대상 | 위치 | 용도 |
|---|---|---|
| 장애 알림 | Slack `#point-alert` + DR 알림 메일 | 상시. **AWS 장애 시 AWS 측 알림이 수신되지 않을 수 있으므로 GCP 측 알림(제목 `[P1]`·`[P2]`, §1-2)을 기준으로 판단한다** |
| 평시 상황판 | GCP 콘솔 → Monitoring → Dashboards → **"Point DR - 평시 상황판 (standby)"** | 장애 판정(§1) — 복제·VPN·Cloud SQL |
| 운영 상황판 | 동일 위치 → **"Point DR - 운영 상황판 (전환 후)"** | Failover 후 운영(§3). 평시에는 일부 항목이 비어 있는 것이 정상 |
| Failover 실행 | GitHub → point-infra → Actions → **dr-failover** | §2 |
| Failback 실행 | Actions → **dr-failback** (`verify`·`teardown-compute` 만 자동화, 데이터 단계는 수동) | §5 |
| 기록 | 해당 장애·훈련의 GitHub 이슈 (없으면 먼저 생성) | 전 과정 |

### 0-5. 정기 점검 (월 1회, Ops)

| # | 점검 항목 | 방법 | 정상 기준 |
|---|---|---|---|
| 1 | 복제 동작 | 평시 상황판 "복제 신호(commit/s)", "복제 구독 세션" | 정상(초록), 구독 세션 ≥ 1 |
| 2 | RDS 슬롯 누적 | AWS CloudWatch → RDS `point-prod-pg` → `OldestReplicationSlotLag` | 수 MB 이하. **GB 단위로 증가 중이면** 구독 단절 → §5-2 2~6단계로 슬롯 정리·재구독 |
| 3 | VPN 터널 | 평시 상황판 "VPN UP" | 4개 |
| 4 | GCP 이미지 동기화 | Artifact Registry `point-apps` 의 user-service·point-command·point-query·db-migration·web 최신 태그가 ECR 과 동일 | 동일 |
| 5 | DR 시크릿 일치 | §6 해시 비교 | 전 항목 "같음" |
| 6 | 구독 해제 준비 | Cloud SQL 에 `scripts/dr/promote-prep.sql` 적용 여부 (재구독 시마다 재적용) — `point_migrator` 의 앱 계정 LOGIN 전환 권한 | 적용 기록이 이슈에 존재 |
| 7 | 스모크 테스트 계정 | `DR_SMOKE_EMAIL` 계정이 **AWS prod 에 가입**되어 있음 (복제로 Cloud SQL 에도 생성됨) | 존재. DR 기간에 신규 가입한 계정은 초기화(§5-2) 시 삭제됨 |
| 8 | DNS 대기 상태 | Route 53 `alliwant.store` Secondary 레코드 = `dr-ingress-ip`, 전환 플래그 `aws`. 점검 페이지 주소(`point-dr-maintenance-ip`) 응답 200 (§4) | 일치 |
| 9 | 로그 이관 준비 (#448) | GitHub environment `dr-archive-export`, Variable `GCP_DR_ARCHIVE_SA`, Secret `AWS_DR_ARCHIVE_ROLE_ARN` | 존재 |
| 10 | 비상 연락망 | §1-1 역할별 정·부 담당자 | 최신 |

## 1. 장애 선언 기준

> **원칙:** DR 가동 여부는 담당자의 판단이 아니라 아래 신호와 조건으로 결정한다. 조건 충족 시 선언하고, 미충족 시 선언하지 않는다.

### 1-1. 역할

| 역할 | 책임 |
|---|---|
| **IC** (Incident Commander) | 신호 확인, 장애 위치 판별, DR 선언, 단계 진행 지휘, 중단 판단. **직접 조치하지 않는다** |
| 승인자 | `dr-production` 환경 승인 (ADR-0011). IC 와 다른 인원 |
| 운영자 (Ops) | 워크플로 실행·관찰, 구독 해제(§2-3) 등 수동 단계 수행 |
| 기록자 | 시각·신호 값·결정 사항을 장애 채널과 이슈에 기록 (1-5 양식) |

- 정 담당자가 **15분 이내** 응답하지 않으면 부 담당자가 역할을 승계한다.

### 1-2. 판정 신호

AWS 장애 중에는 AWS 경로 알림이 지연·누락될 수 있으므로 **GCP 경로 알림을 기준으로 판단한다.** AWS 공식 장애 공지는 지연되는 경우가 많으므로 공지 부재를 이유로 판정을 보류하지 않는다.

| 신호 | 경로 | 실패 조건 | 알림 (Slack·메일 제목) | 의미 | 상태 |
|---|---|---|---|---|---|
| 외부 접속 확인 (Uptime Check `point-site-health`, `/api/health`, 서울·오레곤·유럽) | GCP | 2개 이상 지역 동시 실패 (60초 주기, 약 1~2분) | `[P1] 서비스 외부 접속 실패 — 2개 이상 지역 동시` | 외부에서 서비스 접속 불가 | 구축 (#303) |
| ALB 직접 확인 | AWS | 3분 연속 무응답 | 없음 — 아래 명령으로 직접 확인 | AWS 로드밸런서·앱 무응답 | 미구축 (현재 Route 53 헬스체크는 DNS 전환 플래그용, §4) |
| ALB 오류율 | AWS | 5xx 급증 | AWS CloudWatch 알람 (#404) | 앱 오류 또는 전체 중단 | 구축 — AWS 경로이므로 리전 장애 시 미수신 가능 |
| 헬스체크 DB 항목 | 위 응답 본문 | DB 항목만 DOWN | — | 앱은 정상, DB 연결 불가 | - |
| 복제 신호 (Cloud SQL `point` DB 쓰기량) | GCP | 2분 이상 commit/s < 0.2 | `[P1] DR 복제 멈춤 — Cloud SQL point DB commit 2분 정지` | AWS → GCP 복제 중단 | 구축 (#303) |
| VPN 터널 | GCP | 4개 모두 Down 3분 | `[P2] DR VPN 터널 전부 끊김 — 3분` | 클라우드 간 네트워크 단절 | 구축 (#303) |
| AWS Health 이벤트 (서울: EC2·EKS·ELB·RDS·ElastiCache) | AWS | 이벤트 발생 | — AWS Health Dashboard 직접 확인 | AWS 공식 장애 인정 | 미구축 |

```bash
# ALB 직접 확인 — 응답 코드와 소요 시간. 000 또는 timeout 이면 실패
curl -s -o /dev/null -w "%{http_code} %{time_total}s\n" --max-time 10 https://alliwant.store/api/health
```

> 평시 상황판의 "복제 신호"·"복제 구독 세션" 항목은 **승격 이후 빨간색이 정상**이다 (복제 수신 종료).

### 1-3. 장애 위치 판별 (✕ 실패, ○ 정상, - 무관)

| 판정 | 외부 접속 | ALB 직접 | ALB 오류 | DB 항목 | 복제 신호 | VPN | 조치 |
|---|---|---|---|---|---|---|---|
| **AWS 리전 장애** | ✕ | ✕ | ✕ 또는 지표 없음 | - | ✕ | ✕ | **1-4 조건 판정** |
| 앱 장애 | ✕ | ✕ | ✕ | - | ○ | ○ | 최근 배포 확인 → ArgoCD 롤백 |
| RDS 장애 | ✕ | ✕ | ✕ | ✕ | ✕ | ○ | RDS Multi-AZ 장애조치 완료 대기·확인 |
| DNS 장애 | ✕ | ○ | ○ | ○ | ○ | ○ | DNS 레코드·설정 확인 |
| 복제 경로 단독 장애 | ○ | ○ | ○ | ○ | ✕ | ✕ 또는 ○ | P1: VPN·구독 복구. **DR 가동하지 않음** |
| 감시 측 장애 | 1개 지역만 ✕ | ○ | ○ | ○ | ○ | ○ | 관찰 지속 |

### 1-4. 가동 조건 — 아래 조건을 **모두** 충족 시 선언

1. 외부 접속 확인(2개 이상 지역)과 ALB 직접 확인이 **모두** 실패한다.
2. 1-3 판정 결과가 **AWS 리전 장애**이다.
3. 최초 실패 시각(**T0**)부터 **15분** 동안 1번 상태가 지속된다. 중간에 회복되면 T0 를 재설정한다.
4. 아래 제외 상황에 해당하지 않는다.

| 제외 상황 | 대체 조치 |
|---|---|
| **직전 변경**: T0 이전 30분 이내 배포·인프라 변경 존재 (ArgoCD 동기화 이력, Terraform apply 이력) | 우선 롤백. 롤백 후 10분 이내 회복되지 않으면 제외를 해제하고 3번을 재판정 |
| **외부 접속만 실패**: ALB 직접 확인 정상 | 1-3 의 DNS 장애 또는 감시 측 장애로 처리 |
| **데이터 오류**: 잘못된 삭제·수정 | RDS 시점 복구(PITR). 오류도 그대로 복제되므로 DR 로 해결되지 않음 |

- **단축:** AWS Health 이벤트가 있으면 3번의 15분을 **5분**으로 단축한다.
- **예외 결정:** 조건과 다르게 결정하려면 IC 와 승인자가 합의하고 사유를 1-5 기록에 남긴다.

### 1-5. 선언 기록 (기록자, 장애 채널 게시)

```
[DR 선언] 시각 HH:MM KST  IC ___  승인자 ___
T0 HH:MM KST (경과 __분)
외부 접속 실패 지역 __/3, ALB 직접 확인 실패 (HH:MM~)
판정: AWS 리전 장애 — 복제 신호 __, VPN __, ALB 오류 __
직전 30분 변경: 없음 (ArgoCD/Terraform 이력 확인)
AWS 장애 공지: 있음 / 없음
모드: 실전 / 훈련
```
이 기록의 첫 줄을 `dr-failover.yml` 실행 시 `reason` 입력값으로 사용한다.

## 2. Failover 절차

> **전체 흐름:** 실행(1분) → 승인 → GKE 생성(약 7분) → RPO 기록(약 1분) → 구독 해제(수동, 1분) → 승격(10초) → 앱 Ready → DNS 전환(약 2분) → 외부 접속 확인(약 2분) → 스모크 테스트
> **2026-12-11 실측:** 선언 → 실행 4분 30초, 실행 → 외부 접속 정상 약 15분.

### 2-1. 워크플로 실행 (운영자) · 승인 (승인자)

1. GitHub → point-infra → **Actions → dr-failover → Run workflow** (브랜치 `main`)
    - `reason`: 1-5 기록의 첫 줄
    - `drill`: **실전은 체크 해제(false)**. 체크(true) 시 훈련 모드로 동작하며, 실 DB 대신 복제본(클론)을 사용하고 DNS 를 변경하지 않는다
2. 승인자: 실행 화면 **Review deployments → dr-production → Approve**
3. 기록자: 승인 시각 기록 (RTO 산정 기준)

CLI 실행: `gh workflow run dr-failover.yml -R JWDJM/point-infra --ref main -f reason="<1-5 첫 줄>" -f drill=false`

### 2-2. 단계별 확인 — 워크플로 화면에서 각 단계의 성공 여부를 확인한다

| # | 워크플로 단계 | 실측 소요 | 정상 기준 | 이상 시 조치 |
|---|---|---|---|---|
| 3 | `[3] Cloud SQL 준비` | 수 초 | 로그 `state=RUNNABLE` | GCP 콘솔에서 Cloud SQL `point-dr-pg` 상태 확인. 유지보수 중이면 종료 후 Re-run |
| 4-5 | `[4-5] GKE + ArgoCD 생성` | 약 7분 | `Apply complete!` | **Re-run failed jobs** 1회 (Terraform 은 생성 완료된 리소스를 건너뜀). 재실패 시 오류 문구를 IC 에 보고하고 장애 이슈에 첨부 |
| 6 | `[6] 마지막 복제 시각 기록` | 약 1분 | `last_replicated_at` 값 출력 | 값을 얻지 못해도 기록 후 진행 (RPO 는 사후 산정 가능) |
| 7 | `[7] Cloud SQL 승격` | 대기 + 10초 | 요약(Summary)에 **"⏸ 구독 해제 대기"** 표시 → **즉시 §2-3 수행** → 로그 `[gate]` 통과, 앱 계정 LOGIN, drift 건수 출력 | 20분(`DR_SUB_WAIT`) 이내 구독이 해제되지 않으면 승격 중단 → §2-3 완료 후 Re-run failed jobs |
| 8 | `[8] ... Ready 대기` | 수 초~3분 | 3개 서비스 rollout 완료 | `kubectl -n point get pods` 로 상태 확인 (§3-2). `ImagePullBackOff` = 이미지 부재(§0-5 4번), `CreateContainerConfigError` = 시크릿 부재(§6) |
| 8-1 | `[8-1] GCP 로드밸런서 준비 대기` | 약 6분 (2026-12-14 실측: DNS 전환 후 502·404 → 200) | 로그 `[gateway] 준비 완료 — / 200, /api/health 200`. 그동안 사용자는 점검 페이지 (§4) | 15분(`GATEWAY_WAIT_SECONDS`) 초과 시 실패 — DNS 는 바뀌지 않는다. `kubectl -n point get gateway,httproute` (Programmed·Accepted) 확인 후 Re-run failed jobs |
| 9 | `[9] DNS 전환` | 약 2분 | 로그에 GCP IP 로 변경된 결과 출력 | §4. 수동 실행: `./scripts/dr/switch-dns.sh to-gcp` |
| 10 | `[10] 스모크 테스트` | — | 로그인·잔액·내역 200, 이벤트 503 | 외부 `/api/health` 200 대기 후 실행 (#507). 2026-12-14 전체 훈련 통과. 실패 시 §2-4 로 직접 확인 |

### 2-3. 구독 해제 (운영자, 등급 ③) — 7단계 요약에 "구독 해제 대기" 표시 시 즉시 수행

Cloud SQL 은 일반 계정으로 복제 구독을 삭제할 수 없으므로(ADR-0029) 관리자 계정으로 수동 삭제한다. 구독이 해제되지 않으면 승격이 시작되지 않는다.

```bash
cd point-infra && git pull
gcloud auth login                     # 로그인 상태이면 생략
./scripts/dr/teardown-subscription.sh
```

1. 스크립트가 GKE 접속 정보를 받고 임시 파드(`dr-sub-teardown`)를 생성한다.
2. `Password:` 프롬프트에 Cloud SQL `postgres` 비밀번호를 입력한다 (입력 내용은 화면에 표시되지 않음, 명령줄에 비밀번호를 기재하지 않는다).
3. **정상 기준:** 마지막에 `remaining_subscriptions = 0` 출력, 파드 자동 삭제. 실측 33초.
4. 워크플로 7단계 로그에서 `[gate]` 대기가 종료되고 승격이 진행되는지 확인한다 (최대 1분).
5. 기록자: 시각·결과를 장애 이슈에 댓글로 기록한다 (AGENTS §4.1 ③ 사후 기록).

| 증상 | 조치 |
|---|---|
| `클러스터 point-dr-gke 를 찾을 수 없다` | 4-5 단계 미완료. 완료 후 재실행 |
| `password authentication failed` | 비밀번호 오입력. 재실행 |
| `subscription "dr_subscription" does not exist` | 이미 해제됨. 워크플로 진행 여부만 확인 |
| 파드 잔존 | `kubectl -n point delete pod dr-sub-teardown` |

### 2-4. 외부 접속 확인 · 스모크 테스트 (운영자)

DNS 전환 후 **약 2분** 경과 시점에 수행한다.

```bash
curl -s -o /dev/null -w "%{http_code}\n" https://alliwant.store/              # 200
curl -s -o /dev/null -w "%{http_code}\n" https://alliwant.store/api/health    # 200
curl -s -o /dev/null -w "%{http_code}\n" https://alliwant.store/api/events/attendance   # 503 (DR 중 이벤트 점검, 정상)
```

- 200 응답 확인 후 브라우저로 **로그인 → 잔액 → 내역** 을 직접 확인한다.
- 스모크 테스트 재실행: 워크플로 `[10]` 단계만 Re-run 하거나, 로컬에서 `DR_BASE_URL=https://alliwant.store SMOKE_EMAIL=<계정> SMOKE_PASSWORD=<비밀번호> ./scripts/dr/smoke-test.sh` 를 실행한다 (비밀번호는 셸 기록에 남지 않도록 `read -s SMOKE_PASSWORD` 로 입력).
- 로그인 **401** 은 스모크 계정이 Cloud SQL 에 없는 경우이며 서비스 장애가 아니다 (§0-5 7번).
- 5분 경과 후에도 `/` 가 200 이 아니면 §3-2 로 파드·Gateway 상태를 확인한다.

### 2-5. 공지 · 완료 기록

- **공지:** 이벤트 점검 공지, 상태 페이지. **"이벤트 보상은 서비스 정상화 후 지급"** (미반영 당첨은 Failback 11단계에서 반영, ADR-0018)
- **완료 기록 (기록자, 장애 이슈):** 승인 시각, 단계별 소요 시간, 외부 접속 정상 시각, 최종 RTO, `last_replicated_at`(RPO 근거). 훈련인 경우 `dr-drill-plan.md` 결과 표에도 기록한다.
- **RPO 산정:** 장애 후 `now() - ts` 는 "장애 발생 후 경과 시간" 이며 RPO 가 아니다. 실제 RPO = (AWS 중단 시각 T0, AWS 기록으로 사후 확정) − `last_replicated_at`.

## 3. DR 운영 (GCP 서비스 기간)

### 3-1. 운영 상황판 — GCP 콘솔 → Monitoring → Dashboards → "Point DR - 운영 상황판 (전환 후)"

위에서 아래, 왼쪽에서 오른쪽 순서로 확인한다.

| 순서 | 항목 | 정상 기준 | 이상 시 조치 |
|---|---|---|---|
| ① | 외부 접속 성공률, 미해결 알림 | 100%, 미해결 알림 없음 | §2-4 확인, 알림 내용 확인 |
| ② | 5xx 비율, p95 응답 시간, 응답 코드별 요청 수 | 5xx 0% 근접, p95 수십 ms | ③ 항목에서 원인 서비스 식별 |
| ③ | 파드 CPU·메모리·재시작, 노드 CPU | 재시작 0, 노드 CPU 여유 | 재시작 발생 시 `kubectl -n point describe pod <이름>` 의 Last State 확인 |
| ④ | Cloud SQL CPU·디스크 사용률, DB 세션 유형, commit/s | CPU·디스크 80% 미만 | 디스크 80% 초과 알림(`[P2]`) 수신 시 디스크 증설 검토 |

### 3-2. 클러스터 접속 · 상태 조회 (조회 전용, 등급 ①)

```bash
gcloud container clusters get-credentials point-dr-gke --location=<존, 예: asia-northeast3-a> --dns-endpoint
kubectl -n point get pods                      # 전부 Running (db-migration 은 Completed)
kubectl -n point get gateway,httproute         # gateway PROGRAMMED True
kubectl -n point get gcpbackendpolicy          # 5개 모두 Attached (Cloud Armor 연결)
kubectl -n point logs deploy/point-query --tail=50
```

> 조회만 수행한다. `kubectl apply/delete/edit/scale` 은 사용하지 않는다 (AGENTS §4.1 ④ — 변경은 Git → ArgoCD).

### 3-3. ArgoCD 화면 접속 (선택)

DR 환경의 ArgoCD 는 인터넷에 노출하지 않는다 (AWS 와 달리 IP 기반 접근 제한 수단이 없음). 담당자 PC 에서 port-forward 로 접속한다.

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo   # 비밀번호 (화면 표시만)
kubectl -n argocd port-forward svc/argocd-server 18443:443
```

- 접속 주소 **https://localhost:18443** (http 아님). 인증서 경고는 "고급 → 계속". 계정 `admin`.
- 클러스터 재생성 시마다 비밀번호가 변경된다.
- Cloud Shell 웹 미리보기로는 접속할 수 없다 (ArgoCD 가 HTTP 를 HTTPS 로 리다이렉트).

### 3-4. 로그 · 보안 차단 확인 — GCP 콘솔 → Logging → 로그 탐색기

| 조회 대상 | 쿼리 |
|---|---|
| 앱 오류 | `resource.type="k8s_container" AND resource.labels.namespace_name="point" AND severity>=ERROR` |
| LB 요청 실패 | `resource.type="http_load_balancer" AND httpRequest.status>=500` |
| 응답 전 연결 종료 | `resource.type="http_load_balancer" AND jsonPayload.statusDetails="client_disconnected_before_any_response"` |
| Cloud Armor 차단 | `resource.type="http_load_balancer" AND jsonPayload.enforcedSecurityPolicy.outcome="DENY"` |
| Cloud Armor 차단 예정 (preview) | `resource.type="http_load_balancer" AND jsonPayload.previewSecurityPolicy.outcome="DENY"` |
| DB 연결 한도 초과 | `resource.type="cloudsql_database" AND textPayload:"remaining connection slots"` |

- Cloud Armor 정책: `point-dr-armor` (`envs/gcp-dr-standby/cloud-armor.tf`, #230). 정상 사용자 차단 시 로그의 규칙(priority)을 확인하여 IC 에 보고한다. 규칙 변경은 PR → CI 로 수행한다.

### 3-5. 용량 한계

- 2026-12-11 DR 부하 테스트(#452): 조회 약 **600 RPS 까지 p95 10ms 대**. 그 이상에서는 point-query 확장에 따라 Cloud SQL 연결 한도(`max_connections` 100)에 도달하여 응답이 중단되었다.
- 조치 (#489): DR 앱의 파드당 DB 연결 수를 5개로 축소하고 point-query 최대 파드 수를 14개로 확대하였다. 재측정 결과와 노드 수는 #489 참조.
- DB 연결 한도 초과 로그(§3-4) 발생 시 IC 에 보고한다.

### 3-6. DR 기간 금지 사항

- event-service 를 DR 환경에 배포하지 않는다 (ADR-0004).
- AWS 가 복구되더라도 **Failback 절차(§5-1) 없이 DNS 를 AWS 로 전환하지 않는다.** DR 기간 중 GCP 에 기록된 데이터가 AWS 에 존재하지 않는다.
- AWS 의 보상 Stream consumer(point-command)를 활성화하지 않는다 (§5-1 1단계 확인, 11단계에서 활성화).
- 콘솔에서 리소스를 직접 변경하지 않는다 (AGENTS §4.1 ④).

## 4. DNS 전환 방식 (ADR-0016, Proposed)

| 장애 범위 | 전환 방식 | 비고 |
|---|---|---|
| (A) AWS 서울 리전(`ap-northeast-2`) 단일 리전 장애 | Route 53 Failover 레코드. Health Check 는 글로벌 데이터 플레인에서 동작하므로 리전 장애 시에도 판정·응답이 유지된다. 승인 기반(ADR-0011) 전환은 Primary Health Check 를 Invert 하거나, GCP 측 "전환 플래그" 엔드포인트를 Health Check 대상으로 지정하고 GCP 에서 플래그를 변경하는 방식으로 수행한다 | TTL 60s, 약 1~2분 |
| (B) AWS 글로벌 컨트롤 플레인(Route 53 API, IAM) 장애 | Route 53 API 를 호출하지 않는 방식 필요: ① 위 "GCP 전환 플래그" Health Check (데이터 플레인만 사용), ② AWS 외부 독립 권한 DNS(예: Cloudflare) 전면 배치 또는 Route 53 과 Secondary DNS 병행 | 방식 확정은 ADR-0016 |
| ✗ 도메인 등록기관 NS 변경 | 사용하지 않음 | TLD NS TTL(통상 24~48시간)로 RTO 30분 달성 불가 |

- (A) 구현 (#279): `global/aws/dns` 의 `dr_dns_failover_enabled = true` 이면 prod 주소가 Failover 레코드(Primary = AWS ALB, Secondary = `dr-ingress-ip`)로 구성된다. Primary 헬스체크 `point-dr-dns-flag` 는 GCP 공개 객체 `gs://point-platform-dr-dns-flag/dr-flag` 의 값이 `aws` 일 때만 정상으로 판정한다.
- `switch-dns.sh to-gcp` 는 플래그를 `gcp` 로 변경하고(gcloud 사용, AWS API 미사용) `alliwant.store` 가 `dr-ingress-ip` 로 조회될 때까지 대기한다 (헬스체크 30초 × 3 + TTL 60초, 통상 2~3분). Failback 시에는 `to-aws` 를 사용한다.
- ⚠️ 플래그 버킷·객체가 삭제되면 헬스체크가 실패하여 prod 트래픽이 DR 로 전환된다 (버킷 `prevent_destroy` 적용).

**점검 페이지 구축 현황 (ADR-0030, 2026-12-14 KST 기준)**

| 단계 | 내용 | 상태 |
|---|---|---|
| 1 | GCS 정적 페이지 + 상시 운영 GCP HTTPS LB (`envs/gcp-dr-standby/maintenance-page.tf`, 주소 `point-dr-maintenance-ip`). 30초 주기로 자동 재접속하여 DNS 원복 시 원래 사이트로 이동 | 완료 (#514) |
| 2 | AWS ALB 보안그룹 80 에 Route 53 헬스체크 대역 허용 — GLOBAL `15.177.0.0/18`(실제 요청 출발지) + 3개 리전 (`30-cluster`, 작업 서버 apply) | #525·#527·#529 |
| 3 | Route 53 2단 Failover — prod Primary 가 `origin.alliwant.store` 한 쌍(Primary = ALB + 헬스체크 `point-prod-alb`(HTTP 80, 30초 × 3) / Secondary = 점검 페이지)을 가리킨다 (`global/aws/dns/maintenance.tf`) | #508 3/3 |

- 3단계 적용 후: ALB 가 응답하지 않으면 약 2~3분 뒤(30초 × 3 + TTL 60초) 새 사용자는 점검 페이지를 본다. ALB 가 살아나면 자동으로 AWS 로 돌아오고, DR 승인 후 깃발이 `gcp` 로 바뀌면 GCP 서비스로 간다. 점검 페이지는 60초마다 새로고침한다.
- Failback 쓰기 중단(§5-1 7단계)은 ALB 가 살아 있어 점검 페이지로 넘어가지 않는다 → 사전 공지로 대응한다.
- 되돌리기: `global/aws/dns` 의 `maintenance_failover_enabled = false` PR → CI apply (Primary 가 다시 ALB 를 직접 가리킨다).

## 5. Failback 절차 (계획된 점검)

> **전체 흐름 (예상, 실제 장애 후 Failback 미실시):** 착수 확인(10분) → 사전 점검(10분) → RDS 단독 데이터 보존(5분) → Cloud SQL 발행 생성(5분) → 🧑 RDS 초기화·역방향 구독 → 초기 복사(데이터 양에 따라 수 분 이상) → ⏸ 쓰기 중단 → 최종 비교 → 🧑 RDS 구독 제거·보정 → DNS AWS 전환(약 2분) → ▶ 쓰기 재개 → Redis 위치 되감기 → 정방향 복제 재구성(20~30분) → GKE 삭제
> **영향:** 사용자 쓰기 중단(⏸~▶) **15~20분 예상**, 전체 1~2시간. 조회(잔액·내역)는 중단 기간에도 가능하다.

| 상황 | 적용 절 |
|---|---|
| **실제 장애** 후 — GCP 에 실 고객 데이터가 기록됨 | **§5-1** (GCP 데이터를 AWS 로 이관) |
| **훈련·부하 테스트** 후 — GCP 데이터 폐기 가능 | **§5-2** (GCP 데이터 폐기 후 복제 재구성) |
| DR 기간 로그 이관·조회 | §5-3 |

### 5-1. Failback — GCP 데이터를 AWS 로 가져오기

#### 개요

Failover 이후에는 **GCP DB(Cloud SQL)가 원본**이며, AWS DB(RDS)는 장애 시점 상태로 정지해 있다. 본 절차는 **RDS 를 Cloud SQL 최신 상태와 일치시킨 후 서비스를 AWS 로 전환하고, 평시의 AWS → GCP 복제 구성으로 복원**하는 것을 목적으로 한다.

동기화는 평시 복제를 **역방향으로 일시 구성**하여 수행한다 (역방향 복제, ADR-0020 방법 A). RDS 대상 테이블을 비운 후 Cloud SQL 데이터를 초기 복사하고 이후 변경분을 수신한다. 복제가 따라잡은 시점에 Cloud SQL 쓰기를 중단하고, 양측 데이터 일치를 확인한 후 서비스를 AWS 로 전환한다.

| 항목 | 내용 |
|---|---|
| 수행 인원 | 운영자 1명, 확인자 1명, RDS 작업 담당(🧑) 1명. IC 지휘 |
| 등급 | ③ (데이터 작업) — **착수 전** DR 기록 이슈에 사전 계획 댓글, **완료 후** 결과 댓글. 쓰기 중단 시각은 사용자 공지와 일치시킨다 |
| 🧑 단계 (5·9단계) | RDS(운영 DB) 데이터를 변경하는 SQL 이다. `cdc/reverse-subscription.sql` 을 사용하며 (AGENTS §4 예외, #521), **실행은 RDS 담당이 하고 확인자가 실행 전 화면을 함께 확인한다.** AI 는 실행하지 않는다 (§4.1 ⑦ 제외 대상) |
| 착수 조건 | AWS 정상 (§1 신호 전체 정상), 이벤트 시간(prod Sync Window) 외, 사용자 공지("포인트 사용 일시 중단 HH:MM~HH:MM") 완료 |
| 미검증 항목 | Cloud SQL 에서 `REPLICATION` 계정 생성 가능 여부, RDS → Cloud SQL 구독 접속 (경로는 2026-12-14 확인 완료: RDS 서브넷 라우팅에 GCP 대역 존재, RDS 보안그룹 아웃바운드 허용). 최초 수행 시 결과를 본 절과 SQL 파일 주석에 기록한다 |

#### 용어 정의

§5-2 용어 정의(복제·구독·슬롯·WAL·NOLOGIN·TRUNCATE·FK·초기 복사·임시 파드·작업 서버)를 따른다. 추가 용어는 다음과 같다.

| 용어 | 정의 |
|---|---|
| 역방향 복제 | 평시와 반대 방향(**Cloud SQL → RDS**)의 복제. Failback 기간에만 구성한다 |
| 발행 (publication) | 변경 사항을 내보낼 테이블 목록. 역방향은 Cloud SQL 의 `dr_reverse_publication` (6개 테이블, heartbeat 제외) |
| 역방향 구독 | RDS 가 Cloud SQL 발행을 수신하는 연결. 명칭은 `dr_reverse_subscription` 으로 고정한다 (이후 단계에서 참조) |
| 쓰기 중단 | Cloud SQL 에서 서비스 계정 `user_service`·`point_command` 의 로그인을 차단하여 신규 쓰기를 막는 조치. 조회 계정 `point_query` 는 유지하므로 잔액·내역 조회는 가능하다 |
| `last_replicated_at` | Failover `[6]` 단계에서 기록한 최종 복제 시각. 이 시각 이후 RDS 에만 기록된 데이터가 존재할 수 있다 |

#### 절차 요약

| # | 작업 | 담당 · 등급 | 완료 기준 |
|---|---|---|---|
| 1 | 착수 확인: AWS 정상, 보상 consumer 비활성, 사전 계획 댓글 | 운영자 · ①③ | `verify` 성공, consumer 비활성 확인 |
| 2 | 양측 사전 점검 + RDS 기존 슬롯 삭제 | 운영자 · ① + ⑦ 대상 | 점검 항목 전체 정상, RDS 슬롯 0 |
| 3 | RDS 단독 데이터 목록 보존 | 운영자 · ① | 결과 파일 2개, 이슈에 건수 기록 |
| 4 | Cloud SQL 역방향 발행 생성 | 운영자 · ③ | 발행 대상 테이블 6개 |
| 5 | 🧑 RDS 대상 테이블 초기화 + 역방향 구독 생성 | RDS 담당 · ③ | `CREATE SUBSCRIPTION` |
| 6 | 초기 복사 완료 대기 | 운영자 · ① | 6개 테이블 모두 `r` |
| 7 | ⏸ Cloud SQL 쓰기 중단 | 운영자 · ③ | 서비스 계정 접속 0, 잔여 변경 0 |
| 8 | 최종 비교 | 운영자 · ① | [1]·[2]·[5] 일치 |
| 9 | 🧑 RDS 역방향 구독 제거 + 시퀀스·잔액 보정 → Cloud SQL 발행 정리 | RDS 담당 · ③ | 구독 0, 슬롯 0, drift 0 |
| 10 | DNS AWS 전환 ▶ 쓰기 재개 | 운영자 | 플래그 `aws`, 브라우저 확인 |
| 11 | Redis 위치 되감기·보상 재개 (6-1~6-5) | 운영자 · ③ | pending 0, DLQ 확인 |
| 12 | 정방향 복제 재구성 (= §5-2 3~6단계) | 운영자 · ③ | 7개 테이블 `r`, 지연 1초 내외 |
| 13 | GKE 삭제 | 운영자 + 승인자 | `Destroy complete!` |
| 14 | 로그 이관, 결과 기록, Postmortem | 기록자 | 이슈 댓글 |

> **단계 번호 대응표** (AGENTS §4.1 ⑦·ADR 이 참조하는 이전 번호 → 현재 번호): 1 → 1·2 / 2 → 3~6 / 3 → 7 / 4 → 8 / 5 → 10 / 6-1~6-5 → 11 / 7 → 12 / 8 → 13 / 8-1·9 → 14

> ⚠️ **5단계부터 10단계까지는 중단 없이 연속 수행한다.** 5단계에서 RDS 를 초기화한 후 중단하면 AWS 측 데이터가 빈 상태로 남는다. 이 상태에서는 사용자 영향이 없으나(서비스는 GCP), DNS 를 AWS 로 전환해서는 안 된다.
>
> ⚠️ **AWS 가 복구되더라도 §5-1 완료 전에는 DNS 를 AWS 로 전환하지 않는다** (§3-6).

#### 사전 준비 — 접속 정보 및 임시 파드 (작업 서버)

접속 주소는 §5-2 "사전 준비" 와 동일한 명령으로 조회한다 (이슈·커밋에 기재하지 않는다). 비밀번호는 팀 비밀번호 보관 위치에서 확인하여 **입력 시점에만 사용한다.** `<last_replicated_at>` 은 Failover 워크플로 `[6]` 로그 또는 장애 이슈 기록에서 확인한다 (예: `2026-12-11 11:56:15+09`).

**이하 작업은 AWS 작업 서버에서 수행한다** (RDS·Cloud SQL 양측 접속 가능). SQL 파일은 `main` 브랜치에서 내려받는다.
```bash
kubectl -n default run dr-failback --restart=Never --image=postgres:16-alpine --command -- sleep 14400
kubectl -n default wait --for=condition=Ready pod/dr-failback --timeout=120s
kubectl -n default exec dr-failback -- sh -c 'cd /tmp && for f in scripts/dr/failback-preflight.sql scripts/dr/verify-consistency.sql cdc/reverse-publication.sql cdc/reverse-subscription.sql scripts/dr/fix-sequences.sql scripts/dr/reconcile-wallet.sql cdc/subscription.sql scripts/dr/promote-prep.sql; do wget -q -O "$(basename $f)" "https://raw.githubusercontent.com/JWDJM/point-infra/main/$f"; done; ls -l /tmp/*.sql'
```
**정상 기준:** 파일 7개 출력. 파드는 4시간 후 자동 종료되며 내부 파일도 함께 삭제되므로, 3단계 결과 파일은 즉시 작업 서버로 복사한다.

#### 1단계 — 착수 확인 (10분)

1. GitHub → Actions → **dr-failback** → Run workflow → 단계 `verify`, confirm `FAILBACK` → 승인자 승인
    - **정상 기준:** 로그 `No changes` (AWS prod DB 계층이 코드와 일치 = 정상화 확인)
2. AWS 보상 consumer(point-command 의 Redis Stream 처리)의 **비활성 여부**를 확인한다. 활성 상태에서는 RDS 동기화 중 지급이 선반영되어 충돌한다 (ADR-0018).
    ```bash
    kubectl -n point get deploy point-command -o jsonpath='{.spec.replicas}{"\n"}'
    kubectl -n point get deploy point-command -o jsonpath='{range .spec.template.spec.containers[0].env[*]}{.name}={.value}{"\n"}{end}' | grep REWARD_STREAM_ENABLED
    ```
    - **정상 기준:** `0` 또는 `REWARD_STREAM_ENABLED=false`
    - **이상 시 조치:** 작업을 중단하고 `k8s/overlays/aws-prod` 에서 비활성화하는 PR 을 먼저 머지한다 (ArgoCD 반영 확인 후 재개)
3. DR 기록 이슈에 사전 계획 댓글을 등록한다: 착수·쓰기 중단 예정 시각(KST), 담당자(운영자·확인자·RDS 담당), 본 절 번호

#### 2단계 — 양측 사전 점검 + RDS 기존 슬롯 삭제 (10분)

```bash
kubectl -n default exec -it dr-failback -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W -f /tmp/failback-preflight.sql
kubectl -n default exec -it dr-failback -- psql "host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require" -W -f /tmp/failback-preflight.sql
```

| 항목 | Cloud SQL 정상 기준 | RDS 정상 기준 | 이상 시 조치 |
|---|---|---|---|
| [B] `wal_level` | `logical` | `logical` | 중단 — 파라미터 확인 (Cloud SQL 플래그 `cloudsql.logical_decoding`) |
| [C] 복제 객체 | 구독 없음 (Failover 시 해제) | 발행 `dr_publication`, 슬롯 `dr_subscription` (`active=f`) | Cloud SQL 에 구독 잔존 시 중단 (§2-3 미완료) |
| [D] 6개 테이블 | 전체 `has_pk = t` | 전체 `t` | 기본 키 없는 테이블은 복제 불가 → 중단 |
| [E] 외래 키 | — | 목록 기록 → **5단계 초기화 대상에 포함** (예: `users.refresh_token → users.app_user`) | |
| [F] 앱 계정 | 3개 `t` (DR 서비스 중) | 3개 `t` | |

이어서 RDS 기존 슬롯 `dr_subscription` 을 삭제한다. 명령과 판정 기준은 **§5-2 2단계와 동일**하다 (`active` 가 `t` 이면 중단). 이 슬롯은 장애 시점부터 읽히지 않은 상태로 RDS 디스크에 WAL 을 누적하고 있다.

#### 3단계 — RDS 단독 데이터 목록 보존 (5분)

복제 중단 직전(`last_replicated_at` 이후) RDS 에만 기록된 데이터는 5단계 초기화 시 삭제되므로, 사전에 목록을 보존한다.
```bash
kubectl -n default exec -it dr-failback -- psql "host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require" -W \
  -v since='<last_replicated_at>' -f /tmp/verify-consistency.sql -o /tmp/before-rds.txt
kubectl -n default exec -it dr-failback -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W \
  -v since='<last_replicated_at>' -f /tmp/verify-consistency.sql -o /tmp/before-cloudsql.txt
kubectl -n default cp dr-failback:/tmp/before-rds.txt ./failback-before-rds.txt
kubectl -n default cp dr-failback:/tmp/before-cloudsql.txt ./failback-before-cloudsql.txt
```
- `[3]`·`[4]` 는 한쪽에만 존재하는 데이터 목록이다. RDS 결과에만 있는 행이 삭제 대상 데이터이다.
- 보상 지급 원장은 11단계 Redis 위치 되감기로 재반영된다 (ADR-0018·0019).
- 그 외 행(가입·포인트 사용 등)은 자동 복구되지 않는다. 건수를 이슈에 기록하고 IC 가 사후 처리(개별 보정·안내)를 결정한다.
- 결과 파일에는 회원 번호가 포함되므로 이슈에는 **건수만** 기록한다. 파일은 작업 서버에 보관하고 Postmortem 완료 후 삭제한다.

#### 4단계 — Cloud SQL 역방향 발행 생성 (5분)

```bash
kubectl -n default exec -it dr-failback -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W -f /tmp/reverse-publication.sql
```
1. `postgres` 비밀번호를 입력한다.
2. `dr_reverse_replicator 비밀번호를 두 번 입력한다` 프롬프트에 **신규 비밀번호**를 2회 입력한다 (화면 미표시). 이 값은 5단계에서 1회만 사용하며, 9단계에서 계정과 함께 삭제한다.
3. **정상 기준:** 계정 `rolreplication = t`, 발행 테이블 6행(heartbeat 제외), `wal_level = logical`

| 증상 | 조치 |
|---|---|
| `must be superuser to create replication users` 등 권한 오류 | 중단. Cloud SQL 에서 본 방식 적용 불가 → 결과를 이슈에 기록하고 IC 가 방법 B(점검 중 덤프·복원, ADR-0020) 전환 여부를 결정 |
| `permission denied for table` (발행 생성 시) | `SET ROLE point_migrator` 실패 — `postgres` 의 `point_migrator` 멤버십 확인 (`\du postgres`) |

#### 5단계 — 🧑 RDS 대상 테이블 초기화 + 역방향 구독 생성 (RDS 담당, 확인자 검토 필수)

`cdc/reverse-subscription.sql` 을 RDS 관리 계정(rds_superuser)으로 실행한다. 비밀번호 2개를 입력한다 — RDS 관리 계정(`-W`), `dr_reverse_replicator`(4단계에서 정한 값, 실행 중 입력 칸, 화면 미표시).
```bash
kubectl -n default exec -it dr-failback -- psql "host=<RDS 엔드포인트> port=5432 dbname=point user=<RDS 관리 계정> sslmode=require" -W -v cs_host=<Cloud SQL 사설 IP> -f /tmp/reverse-subscription.sql
```
파일은 다음 순서로 동작한다. 접속·인증이 확인되기 전에는 데이터를 변경하지 않는다.

| 순서 | 동작 | 실패 시 |
|---|---|---|
| 0 | 사전 확인 — RDS slot 잔존(2단계 미완료), 구독 중복, 관리 계정의 `point_migrator` SET 권한, `cs_host` 지정 | 오류 메시지 후 종료. **변경 없음** |
| 1 | `dr_reverse_subscription` 을 중지 상태로 생성 — Cloud SQL 접속·비밀번호·발행 확인 | 종료. **변경 없음** |
| 2 | 단일 트랜잭션 TRUNCATE — 발행 대상 6개 + `users.refresh_token`. `dr_heartbeat` 제외, `CASCADE` 미사용 | 트랜잭션 취소. 구독만 남으므로 `DROP SUBSCRIPTION dr_reverse_subscription;` 후 IC 보고 |
| 3 | 구독 활성화 → 초기 복사 시작 | IC 보고 (테이블이 초기화된 상태) |

**정상 기준:** 마지막 출력에 `subenabled = t`, `pg_subscription_rel` 6행. 오류 발생 시 **재시도하지 않고 중단**하여 IC 에 보고한다.
- 2단계 [E] 에 `users.refresh_token` 외의 외래 키 테이블이 있으면 실행하지 않는다 — 파일의 TRUNCATE 목록 수정이 먼저다.
- 로컬 검증(2026-12-14, PostgreSQL 16 두 대): 사전 확인 4종·비밀번호 오류 시 변경 없음, 정상 시 Cloud SQL 과 동일 데이터·이후 변경 수신, 9단계 정리 후 slot 0 (#523).

| 증상 | 조치 |
|---|---|
| 구독 생성 장시간 대기 / `could not connect to the publisher` | RDS → Cloud SQL 경로 이상. VPN 4개 UP(평시 상황판), Cloud SQL 사설 IP·포트 확인. 복구 전까지 서비스는 GCP 유지 — 사용자 영향 없음 |
| `password authentication failed for user "dr_reverse_replicator"` | 4단계 비밀번호 불일치. 4단계 `\password` 재수행 후 구독 재생성 |

#### 6단계 — 초기 복사 완료 대기 (데이터 양에 따라 수 분 이상)

RDS 에서 조회한다 (5단계와 동일 접속, 조회 전용).
```sql
SELECT srrelid::regclass, srsubstate FROM pg_subscription_rel;
```
- **정상 기준:** 6행 모두 `r`
- `d`·`f`·`s` 는 복사 진행 중이므로 1분 후 재조회한다. 10분 이상 변화가 없으면 RDS 로그(`logical replication`)를 확인한다.

#### 7단계 — ⏸ Cloud SQL 쓰기 중단 (사용자 쓰기 중단 시작)

사용자 공지 시각에 맞춰 착수한다. Cloud SQL 에 `postgres` 로 접속하여 **한 줄씩** 실행한다.
```sql
ALTER ROLE user_service NOLOGIN; ALTER ROLE point_command NOLOGIN;
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename IN ('user_service','point_command');
```
기존 접속까지 종료한다. 실행 시각을 쓰기 중단 시작 시각으로 기록한다.
```sql
SELECT usename, count(*) FROM pg_stat_activity WHERE usename IN ('user_service','point_command') GROUP BY 1;
```
- **정상 기준:** 결과 0행. 잔존 시 `pg_terminate_backend` 를 재실행한다.
```sql
SELECT slot_name, active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)) AS 남은_변경 FROM pg_replication_slots;
```
- **정상 기준:** 역방향 슬롯 `active = t`, `남은_변경` 이 `0 bytes` (수백 bytes 에서 더 이상 감소하지 않으면 동기화 완료로 판단)
- 이 기간 사용자 화면에서는 로그인·포인트 사용 시 오류가 발생하며, 잔액·내역 조회는 가능하다.

#### 8단계 — 최종 비교 (5분)

3단계와 동일한 명령을 결과 파일명만 변경하여 실행한다 (`-o /tmp/after-rds.txt`, `-o /tmp/after-cloudsql.txt`). 이후 비교한다.
```bash
kubectl -n default exec dr-failback -- diff /tmp/after-rds.txt /tmp/after-cloudsql.txt
```
- **정상 기준:** 차이가 **[0] 실행 시각, [6] heartbeat** 에만 존재 (RDS heartbeat 는 계속 갱신되고 Cloud SQL heartbeat 는 장애 시점에 정지). **[1] 테이블별 건수 · [2] 지문 · [5] drift** 일치.
- **이상 시 조치:** **9단계로 진행하지 않는다.** 7단계 잔여 변경을 재확인하고 1분 후 재비교한다. 불일치가 지속되면 IC 에 보고한다. 이 시점은 서비스가 GCP 에 있으므로, 원인 분석 기간 동안 7단계를 원복(`ALTER ROLE ... LOGIN`)하여 서비스를 재개할 수 있다.

#### 9단계 — 🧑 RDS 역방향 구독 제거 + 시퀀스·잔액 보정 → Cloud SQL 발행 정리

**RDS (RDS 담당, 확인자 검토):**
1. 역방향 구독을 삭제한다 — `cdc/reverse-subscription.sql` 하단 정리 명령 `DROP SUBSCRIPTION dr_reverse_subscription;` 을 5단계와 같은 접속에서 실행. 구독 삭제 시 Cloud SQL 측 슬롯도 함께 삭제된다. `SELECT count(*) FROM pg_subscription;` → 0
2. `/tmp/fix-sequences.sql` 을 실행한다. 시퀀스 값은 복제되지 않으므로 RDS 의 다음 채번 값을 수신 데이터보다 크게 조정한다. 미수행 시 쓰기 재개 직후 `duplicate key` 오류가 발생한다.
3. `/tmp/reconcile-wallet.sql` 을 실행한다. 지갑 잔액과 원장 합계의 차이(drift)를 확인·보정한다. **drift 가 0 이 아니면** 출력 목록을 대사 자료로 이슈에 기록한다 (회원 번호 제외, 건수·합계만).

**Cloud SQL (운영자, `postgres`):**
```sql
SELECT slot_name, active FROM pg_replication_slots;
```
- **정상 기준:** 결과 0행. 역방향 슬롯 잔존 시 RDS 구독 삭제 미완료이므로 중단한다.
```sql
SET ROLE point_migrator; DROP PUBLICATION IF EXISTS dr_reverse_publication; RESET ROLE;
DROP ROLE IF EXISTS dr_reverse_replicator;
```
- 계정을 남겨 두면 유효한 비밀번호를 가진 접속 계정이 잔존하므로 반드시 삭제한다 (`cdc/reverse-publication.sql` 하단 정리 절과 동일).

#### 10단계 — DNS AWS 전환 ▶ 쓰기 재개 (약 2분)

로컬 PC 에서 실행한다 (gcloud 로그인 상태).
```bash
./scripts/dr/switch-dns.sh to-aws
```
- 플래그가 `aws` 로 변경되고 `alliwant.store` 가 AWS 로 조회될 때까지 대기한다 (통상 2~3분, §4).
- 이어서 §2-4 의 curl 3건을 실행한다 (`/`·`/api/health` 200, 이벤트는 503 허용). 브라우저로 **로그인 → 잔액 → 내역 → 포인트 사용 1건**을 확인한다.
- 확인 시각을 쓰기 재개 시각(사용자 영향 종료)으로 기록한다.

| 증상 | 조치 |
|---|---|
| 포인트 사용 시 `duplicate key` (500) | 9단계 2번(fix-sequences) 미수행 → RDS 담당이 실행 |
| 잔액이 GCP 운영 시점과 상이 | 8단계 비교 결과·9단계 drift 재확인, IC 보고 |
| 일부 사용자가 GCP 로 접속 | DNS 캐시(TTL 60초). GCP 는 7단계로 쓰기가 차단되어 데이터 분기는 발생하지 않음. 5분 후 재확인 |

#### 11단계 — Redis 위치 되감기 · 보상 재개 (AWS, 운영자)

**consumer 비활성 상태(1단계)에서** 6-1 부터 순서대로 수행한다. Redis 작업은 AI 가 수행하지 않는다 (AGENTS §4.1 ⑦ 제외).

| # | 작업 | 내용 |
|---|---|---|
| 6-1 | consumer group `point-ledger` 위치 되감기 | 보상 Stream 별 `XGROUP SETID <stream> point-ledger <last_replicated_at − 여유(ms)>-0` (대상: `reward:streams` 에 등록된 퀴즈 Stream + 해당 기간 `attendance:{yyyyMMdd}:rewards`). Stream ID 가 밀리초 타임스탬프이므로 시각 기준으로 되감을 수 있다. 3단계에서 삭제된 지급도 재반영되며, 기존 건은 멱등키로 무시된다 (ADR-0019) |
| 6-2 | consumer 재개 | point-command 원복 PR (`REWARD_STREAM_ENABLED=true`·replicas 복원) → pending 0 까지 대기. DR 기간 중 일부만 지급된 이벤트가 이 단계에서 보완된다 (ADR-0018) |
| 6-3 | DLQ 확인·재처리 | `reward:dlq` Stream |
| 6-4 | 대사 | 이벤트별 Redis 당첨자 Set ↔ 원장(`source=EVENT, reference_id=eventId`). 차이 = 누락 → Stream 재등록. 대사 배치 미구현 (ADR-0018 후속) → 수동 쿼리 |
| 6-5 | event-service 재개 | 장애 시점에 진행 중이던 이벤트 종료 후 재개 (신규 참여 방지) |

> **지급 원칙 (ADR-0018):** DB 에 반영된 지급은 유지하고, 미반영 지급만 Redis Stream 잔여 항목으로 반영한다. 경계 조건은 다음과 같다. ① RDS 에만 커밋된 원장은 Stream 에서 이미 처리 완료(`XACK`)되어, 5단계에서 삭제되면 재수신되지 않는다 → 6-1 위치 되감기로 대응. ② DR 기간이 Stream 보존 기간(7일, `XTRIM MINID`)을 초과하면 항목이 삭제된다 → 정리 작업 중지 또는 만료 전 백업. ③ ElastiCache 까지 소실된 경우 미반영 명단은 복원할 수 없다 (ADR-0019).

#### 12단계 — 정방향 복제 재구성 (20~30분)

다음 장애에 대비하여 AWS → GCP 복제를 재구성한다. **§5-2 3~6단계를 동일하게 수행한다** (임시 파드는 `dr-failback` 사용).
- §5-2 2단계(RDS 슬롯 삭제)는 본 절 2단계에서 수행 완료 → RDS 에서 `SELECT count(*) FROM pg_replication_slots;` 결과가 `0` 인지만 확인한다.
- §5-2 3단계의 "구독 0" 확인 → Cloud SQL 구독은 Failover 시 해제되었으므로 `0` 이 정상이다.
- §5-2 6단계 비교의 `<재구독 시각>` 은 본 단계 수행 시각을 사용한다.

#### 13단계 — GKE 삭제 (5~10분)

GitHub → Actions → **dr-failback** → 단계 `teardown-compute`, confirm `FAILBACK`, **`data_steps_done` 체크** → 승인자 승인.
- **정상 기준:** 로그 끝 `Destroy complete!`, `gcloud container clusters list` 결과 없음
- 이어서 `kubectl -n default delete pod dr-failback` 로 임시 파드를 삭제한다.

#### 14단계 — 로그 이관 · 결과 기록 · Postmortem

- DR 기간 로그를 AWS 로 이관한다 (§5-3).
- DR 기록 이슈에 결과 댓글을 등록한다: 단계별 수행 시각(KST), **쓰기 중단 시간(7단계~10단계)**, 3단계 삭제 데이터 건수, 8단계 판정, 9단계 drift, 11단계 재처리 건수.
- Postmortem 을 작성하고, 미검증 항목(4·5단계) 결과를 본 절에 반영하는 PR 을 생성한다.

### 5-2. 훈련 후 초기화 — GCP 데이터 폐기 및 정방향 복제 재구성

#### 개요

평시에는 **AWS DB(RDS)가 원본**이고 **GCP DB(Cloud SQL)는 실시간 복제본**이다. 훈련(Failover) 시 이 관계를 해제하고 GCP 를 원본으로 운영하므로, 훈련 종료 후 AWS 원본 → GCP 복제본 관계를 복원해야 다음 장애 시 전환이 가능하다.

초기화는 **훈련 기간 중 GCP 에 기록된 데이터를 폐기하고, 복제본을 처음부터 다시 수신하는 작업**이다.

| 항목 | 내용 |
|---|---|
| 적용 대상 | 훈련·부하 테스트 등 GCP 데이터가 테스트용이어서 폐기 가능한 경우 |
| 적용 금지 | **실제 장애 후.** GCP 에 실 고객 데이터가 기록되어 있으므로 폐기할 수 없다 → §5-1 Failback (GCP 데이터 이관) |
| 수행 인원 | 운영자 1명 + 확인자 1명. 등급 ③ (데이터 작업) → **착수 전** DR 기록 이슈에 일시·작업 내용 댓글, **완료 후** 결과 댓글 |
| 소요 시간 | 20~30분 |
| 착수 조건 | 서비스가 AWS 로 원복된 상태 (DNS 플래그 `aws`, `switch-dns.sh to-aws` 완료). **부하 테스트 미진행** (6단계가 AWS DB 를 대량 조회) |

#### 용어 정의

| 용어 | 정의 |
|---|---|
| 복제 | AWS DB 의 변경 사항을 GCP DB 에 순차 반영하는 기능 |
| 구독 (subscription) | GCP DB 가 AWS DB 의 변경 사항을 지속 수신하기 위해 설정한 연결 |
| 슬롯 (slot) | AWS DB 측에 기록된 GCP 의 수신 위치. **슬롯이 남아 있으나 읽히지 않으면** AWS DB 는 미전송 변경 기록을 삭제하지 못하고 누적하여 **디스크가 고갈된다** |
| 변경 기록 (WAL) | DB 의 변경 내용을 순서대로 기록한 로그. 복제는 이 로그를 기반으로 동작한다 |
| 앱 계정 잠금 (NOLOGIN) | 서비스 애플리케이션의 GCP DB 로그인을 차단하는 설정. 평시 GCP DB 는 복제만 기록해야 한다 |
| 테이블 초기화 (TRUNCATE) | 테이블의 전체 행을 일괄 삭제하는 명령. 테이블 구조는 유지된다 |
| 외래 키 (FK) | 테이블 간 참조 관계. 참조되는 테이블만 초기화하면 DB 가 거부하므로, 참조하는 테이블을 **동일 명령에 포함**해야 한다 |
| 초기 복사 | 구독 생성 시 AWS DB 의 전체 데이터를 1회 복사하는 과정. 이후에는 변경분만 반영한다 |
| heartbeat | AWS DB 가 1초마다 현재 시각을 기록하는 테이블. GCP 측 값과 비교하여 복제 지연을 산출한다 |
| 임시 psql 파드 | DB 접속 도구(psql)만 포함한 일회용 컨테이너. 사용 후 즉시 삭제한다 |
| 작업 서버 | AWS 내부의 공용 운영 서버 (SSM 접속). AWS DB·GCP DB 양측에 접속 가능하다 |

#### 절차 요약

| # | 작업 | 목적 | 완료 기준 |
|---|---|---|---|
| 0 | (선택) 폐기 대상 데이터 건수 기록 | 폐기 내역 기록 | 이슈에 건수 댓글 |
| 1 | GCP 서비스 서버(GKE) 삭제 | 훈련 시 생성한 서버 삭제, 비용 원복 | 워크플로 성공, 클러스터 목록 없음 |
| 2 | AWS DB 슬롯 삭제 | AWS DB 디스크 고갈 방지 | 슬롯 수 0 |
| 3 | GCP DB 앱 계정 잠금 + 테이블 초기화 | 훈련 데이터 폐기, 쓰기 차단 | `TRUNCATE TABLE` 정상 출력 |
| 4 | GCP DB 구독 재생성 + 승격 권한 재부여 | AWS 데이터 초기 복사 시작 | `CREATE SUBSCRIPTION` |
| 5 | 복제 상태 확인 | 복제 정상 동작 검증 | 아래 기준 3개 충족 |
| 6 | 양측 데이터 일치 확인 | 데이터 정합성 검증 | 결과 일치 |
| 7 | 임시 파드 삭제, 결과 기록 | 작업 종료 | 이슈 댓글 |

> ⚠️ **2단계(슬롯 삭제)는 1단계 완료 직후 수행한다.** 2026-12-10 에 13시간 방치한 결과 AWS DB 에 약 10GB 의 WAL 이 누적되었다.
>
> ⚠️ **2단계 이후 3~4단계를 수행하지 못하고 중단하는 경우:** 디스크는 안전하나 **재구독 전까지 DR 이 불가능하다** (GCP 복제본이 갱신되지 않음). 해당 상태를 이슈에 반드시 기록하고, 이후 3단계부터 재개한다.

#### 사전 준비 — 접속 주소 확인

로컬 PC(또는 Cloud Shell)에서 조회한다. **조회 값은 이슈·커밋에 기재하지 않는다** (공개 저장소).
```bash
# GCP DB 주소 — 결과 중 PRIVATE 항목의 IP
gcloud sql instances describe point-dr-pg --format="value(ipAddresses[].ipAddress,ipAddresses[].type)"
# AWS DB 주소
aws rds describe-db-instances --db-instance-identifier point-prod-pg --query 'DBInstances[0].Endpoint.Address' --output text
```
이하 명령의 `<GCP DB 주소>`·`<AWS DB 주소>` 를 조회 값으로 대체한다. 비밀번호(`postgres`, `dr_replicator`)는 팀 비밀번호 보관 위치에서 확인하며, **화면에 표시하지 않고 입력 시점에만 사용한다.**

#### 1단계 — GCP 서비스 서버 삭제 (GitHub, 5~10분)

1. GitHub → point-infra → Actions → **dr-failback** → Run workflow → 단계 `teardown-compute` → 실행
2. 승인 요청 시 승인자가 승인
3. 완료 후 로그 끝에 `Destroy complete!` 출력 여부 확인
4. 확인 (Cloud Shell): `gcloud container clusters list` → **결과 없음**이 정상

#### 임시 파드 생성 (작업 서버)

**이하 작업은 AWS 작업 서버에서 수행한다.** Cloud Shell 에서 수행하면 `NotFound` 오류가 발생한다 (GCP 서버는 1단계에서 삭제됨).
```bash
kubectl -n default run dr-reset --restart=Never --image=postgres:16-alpine --command -- sleep 3600
kubectl -n default wait --for=condition=Ready pod/dr-reset --timeout=120s
# 필요한 SQL 파일 3개를 파드 내부로 다운로드 (작업 서버에 저장소 불필요)
kubectl -n default exec dr-reset -- sh -c 'cd /tmp && for f in cdc/subscription.sql scripts/dr/promote-prep.sql scripts/dr/verify-consistency.sql; do wget -q -O "$(basename $f)" "https://raw.githubusercontent.com/JWDJM/point-infra/main/$f"; done; ls -l /tmp/*.sql'
```
- **정상 기준:** 마지막 줄에 파일 3개 출력
- 파드는 1시간 후 자동 종료된다. 종료 시 `kubectl -n default delete pod dr-reset` 후 위 3줄을 재실행한다.

#### 2단계 — AWS DB 슬롯 삭제

```bash
kubectl -n default exec -it dr-reset -- psql "host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require" -W
```
`Password:` 프롬프트에 `dr_replicator` 비밀번호를 입력한다 (화면 미표시). `point=>` 프롬프트가 표시되면 접속된 상태이다. 한 줄씩 실행한다.
```sql
SELECT slot_name, active FROM pg_replication_slots;
```
- **정상 기준:** `dr_subscription | f`. **`t` 이면 중단**하고 확인자에게 보고한다 (사용 중인 슬롯).
```sql
SELECT pg_drop_replication_slot('dr_subscription');
SELECT count(*) FROM pg_replication_slots;
```
- **정상 기준:** `0`. `\q` 로 종료한다.

#### 3단계 — GCP DB 앱 계정 잠금 + 테이블 초기화

```bash
kubectl -n default exec -it dr-reset -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W
```
`postgres` 비밀번호를 입력한다. **이하 명령은 반드시 한 줄씩 실행하고 결과를 확인한 후 다음 줄로 진행한다.**

```sql
SELECT count(*) FROM pg_subscription;
```
- **정상 기준:** `0` (훈련 시 구독 해제 완료). **0 이 아니면 중단한다.**
```sql
ALTER ROLE user_service NOLOGIN; ALTER ROLE point_command NOLOGIN; ALTER ROLE point_query NOLOGIN;
```
- **정상 기준:** `ALTER ROLE` 3회 출력 (서비스 3개 로그인 차단)
```sql
TRUNCATE users.app_user, users.user_credential, users.refresh_token, asset.linked_account, point.point_wallet, point.point_ledger, point.refund_request, public.dr_heartbeat;
```
- **정상 기준:** `TRUNCATE TABLE` 출력. **GCP DB 만** 초기화하며 AWS DB 는 변경하지 않는다.
- `users.refresh_token`(로그인 유지 토큰)은 복제 대상이 아니나 `app_user` 를 참조하므로 함께 초기화한다. 누락 시 `cannot truncate a table referenced in a foreign key constraint` 오류가 발생한다. GCP 측 토큰은 훈련 중 생성된 것이므로 폐기해도 무방하다.
- 오류 메시지에 위 목록 외의 테이블이 표시되면(신규 테이블 추가) **`CASCADE` 를 사용하지 않고 중단한다.** `CASCADE` 는 참조 테이블을 자동 삭제하여 삭제 범위를 사전에 확정할 수 없다. 확인자와 아래 명령으로 참조 관계를 조회하여 목록에 추가한다.
  ```sql
  SELECT conrelid::regclass AS 가리키는_표, confrelid::regclass AS 가리킴받는_표 FROM pg_constraint WHERE contype='f' AND confrelid::regclass::text IN ('users.app_user','users.user_credential','asset.linked_account','point.point_wallet','point.point_ledger','point.refund_request','public.dr_heartbeat');
  ```

#### 4단계 — GCP DB 구독 재생성

동일 접속에서 계속 수행한다. 구독 생성에는 GCP DB 가 AWS DB 에 접속할 `dr_replicator` 비밀번호가 필요하며, 명령줄에 직접 기재하지 않고 **프롬프트로 입력받는다.**

> ⚠️ **`\prompt` 는 입력 내용을 화면에 표시한다** (`-W` 의 `Password:` 와 다름). 2026-12-13 초기화 작업 중 해당 화면을 복사·공유하여 비밀번호가 노출되었고, 교체가 필요하였다 (#279). 따라서 입력 전후로 화면 표시를 비활성화·재활성화한다.
```sql
\! stty -echo
```
```sql
\prompt 'dr_replicator 비밀번호: ' pw
```
- `dr_replicator 비밀번호:` 프롬프트에 **비밀번호만** 입력하고 Enter (화면 미표시가 정상). ⚠️ 다음 줄과 함께 붙여 넣으면 다음 줄이 비밀번호로 입력된다.
```sql
\! stty echo
```
- 화면 표시를 재활성화한다. 이후 입력이 표시되지 않으면 이 명령을 재실행한다.
- `stty` 가 동작하지 않아 비밀번호가 화면에 표시된 경우 **해당 화면을 복사·공유하지 않는다.** 결과 공유 시 비밀번호 행을 삭제한다. 이미 공유한 경우 `dr_replicator` 비밀번호를 교체한다 (등급 ③).
```sql
\set rds_conninfo 'host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require password=' :pw
```
```sql
\i /tmp/subscription.sql
```
- **정상 기준:** `CREATE SUBSCRIPTION` 출력. 이 시점에 AWS DB 에 신규 슬롯이 생성되고 초기 복사가 시작된다. **오류 발생 시 중단한다.**
```sql
\unset pw
\unset rds_conninfo
```
- 입력한 비밀번호를 세션 변수에서 삭제한다.
```sql
\i /tmp/promote-prep.sql
```
- 다음 장애 시 자동 승격에 필요한 권한을 재부여한다. 오류 없이 종료되면 정상이다 (반복 실행 안전).

#### 5단계 — 복제 상태 확인 (1~2분 후)

```sql
SELECT srrelid::regclass, srsubstate FROM pg_subscription_rel;
```
- **정상 기준:** 7행 모두 `r` (초기 복사 완료, 실시간 반영 중). `d` 는 복사 진행 중이므로 1분 후 재조회한다.
```sql
SELECT now() - ts AS lag FROM public.dr_heartbeat;
```
- **정상 기준:** `00:00:01` 내외 (복제 지연 약 1초). 수 분 이상이면 중단하고 확인자에게 보고한다.
```sql
SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ('user_service','point_command','point_query');
```
- **정상 기준:** 3행 모두 `f` (서비스 로그인 차단 유지). `\q` 로 종료한다.

#### 6단계 — 양측 데이터 일치 확인

`<재구독 시각>` 에는 4단계 수행 시각을 `2026-12-13 19:00:00` 형식으로 입력한다. 결과는 **파드 내부 파일**(`-o`)로 저장한다. 출력을 `>` 로 작업 서버 파일에 리다이렉트하면 `Password:` 프롬프트까지 파일로 기록되어 응답 대기 상태가 된다 (2026-12-13 실측).
```bash
kubectl -n default exec -it dr-reset -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W \
  -v since='<재구독 시각>+09' -f /tmp/verify-consistency.sql -o /tmp/verify-cloudsql.txt
kubectl -n default exec -it dr-reset -- psql "host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require" -W \
  -v since='<재구독 시각>+09' -f /tmp/verify-consistency.sql -o /tmp/verify-rds.txt
kubectl -n default exec dr-reset -- diff /tmp/verify-rds.txt /tmp/verify-cloudsql.txt
```
- 화면에는 `== [0] …` ~ `== [6] …` 제목만 출력된다 (결과는 파일에 저장).
- **정상 기준:** `diff` 결과 차이가 **[0] 실행 시각**과 **[6] heartbeat 시각** 두 항목에만 존재 (두 명령의 실행 시각 차이에 기인). **[1] 테이블별 건수 · [2] 지문(내용 요약 해시) · [5] drift(지갑 잔액과 원장 합계의 차이, 0 이어야 함)** 가 일치해야 한다. 마지막 `exit code 1` 은 diff 의 "차이 있음" 반환값이며 오류가 아니다.
- 결과 파일에는 회원 번호 등이 포함되므로 **이슈에는 건수와 일치 여부만 기록**하고 파일은 첨부하지 않는다.

#### 7단계 — 정리 · 기록

```bash
kubectl -n default delete pod dr-reset
```
DR 기록 이슈에 결과 댓글을 등록한다: 단계별 수행 시각(KST), 결과(슬롯 0, 7개 `r`, 지연, 6단계 판정), 폐기 데이터 건수.

### 5-3. DR 기간 로그 이관 (GCS → S3, #448) · 조회 (Athena, #455)

#### 이관 — Failback 14단계

```bash
gh workflow run dr-archive-export.yml -R JWDJM/point-infra -f start_date=<DR 시작일 KST> -f end_date=<Failback 완료일 KST> -f issue=<DR 기록 이슈>
```
- environment `dr-archive-export` 승인 후 실행된다. 결과(파일 수·sha256 대조)는 이슈 댓글로 기록된다.
- GCS 아카이브는 **60일 후 삭제**되므로 기한 내에 실행한다. DR 기간이 길어지면 `envs/gcp-dr-standby/dr-obs-archive.tf` 의 `age` 를 늘려 apply 한다.
- GCS 아카이브는 standby 에 위치하므로 13단계 GKE 삭제와 무관하다.

#### 조회 — Athena

이관된 로그는 S3 에서 SQL 로 조회한다. Athena 콘솔 → 워크그룹 `point-prod-dr-archive` → 데이터베이스 `point_prod_dr_archive`, 테이블 `gcp_logs`.

- **`log` 조건은 필수이다** (partition projection `injected`). 값은 S3 `gcp-logs/` 하위 폴더명 — 예: `cloudsql.googleapis.com/postgres.log`, `stdout`, `stderr`
- `dt` 는 UTC 날짜 `yyyy/MM/dd` 형식이다. KST 기간 조회 시 시작일 전일부터 지정한다.
- 쿼리 1회 스캔 한도는 10GB (워크그룹 한도), 결과 보관 기간은 30일이다.

```sql
-- DR 기간 Cloud SQL 에러
SELECT timestamp, severity, textpayload
FROM gcp_logs
WHERE log = 'cloudsql.googleapis.com/postgres.log'
  AND dt BETWEEN '2026/12/10' AND '2026/12/11'
  AND severity IN ('ERROR', 'CRITICAL')
ORDER BY timestamp
LIMIT 100;

-- 앱 컨테이너 로그 — 서비스(컨테이너)별 심각도 건수
SELECT resource.labels['container_name'] AS container, severity, count(*) AS n
FROM gcp_logs
WHERE log = 'stdout'
  AND dt BETWEEN '2026/12/10' AND '2026/12/11'
GROUP BY 1, 2
ORDER BY n DESC;
```

## 6. GCP Secret Manager 등록 (사전 준비, #122)

DR 앱이 사용할 시크릿을 **AWS 와 동일한 값으로** GCP Secret Manager 에 사전 등록한다. Failover 시에는 AWS 접근이 불가할 수 있으므로(ADR-0010) 장애 발생 전 평시에 수행한다.

| 항목 | 내용 |
|---|---|
| 시기 | 최초 1회 + JWT 키 교체·DB 비밀번호 변경 시마다 (AWS 변경 당일 GCP 도 변경). 월 1회 §0-5 점검 시 해시 비교 |
| 수행자 | AWS·GCP 양측에 로그인된 로컬 터미널의 운영자 (값이 화면·파일·셸 기록에 남지 않도록 파이프로만 전달) |
| 명칭 | `point-dr-<서비스>` — Secret Manager ID 에는 `/` 사용 불가. 대상: `db-migration`, `user-service`, `point-command`, `point-query` (event-service 는 DR 대상 아님, ADR-0004). **시크릿 항목(이름)은 Terraform** `envs/gcp-dr-standby/app-secrets.tf` 이 생성하며 ESO 읽기 권한도 해당 항목에만 부여한다 (#142) — 본 절차에서는 값만 등록한다. #122 의 이전 절차(gcloud 로 항목 생성)를 수행한 이력이 있으면, apply 전에 `terraform import 'google_secret_manager_secret.app["<서비스>"]' projects/<프로젝트 ID>/secrets/point-dr-<서비스>` 로 가져온다 (값·버전 유지) |
| 값 | AWS `point-prod/<서비스>` 와 동일한 JSON 키 (`k8s/platform/external-secrets/README.md` 표). 차이는 아래 두 가지 |

- **`DB_URL`**: Cloud SQL Private IP 로 변경 — `jdbc:postgresql://<Cloud SQL Private IP>:5432/point?sslmode=require` (SSL 설정은 `modules/gcp/cloudsql` 구현 기준)
- **`REDIS_HOST`·`REDIS_PORT`**: 등록하지 않음 — DR 환경에는 Redis 가 없으며 point-command 는 `REWARD_STREAM_ENABLED=false` (ADR-0004·0019)
- **동일 값 필수 항목**: `JWT_PRIVATE_KEY`·`JWT_PUBLIC_KEY`(동일 키 쌍 — Failover 후 기존 토큰 유효), `DB_USERNAME`·`DB_PASSWORD`(Cloud SQL 계정은 `scripts/db/app-roles.sql` 을 동일 비밀번호와 `-v migrator_login=LOGIN -v app_login=NOLOGIN` 으로 생성 — 앱 계정은 승격 시 LOGIN, `point_migrator` 는 평시 LOGIN, ADR-0025)

```bash
# 값은 변수·파일에 저장하지 않고 AWS → GCP 로 직접 전달한다. <...> 는 실행 시 채운다 (커밋·이슈에 기재 금지)
# 한 서비스라도 실패하면 즉시 중단한다 (pipefail) → 원인 조치 후 실패한 서비스부터 재실행한다
(
  set -euo pipefail
  CLOUDSQL_URL='jdbc:postgresql://<Cloud SQL Private IP>:5432/point?sslmode=require'
  for svc in db-migration user-service point-command point-query; do
    # 항목은 Terraform 이 생성한다 — 없으면 gcp-dr-standby apply 미완료 (gcloud 로 생성하면 ESO 읽기 권한 없음)
    gcloud secrets describe "point-dr-$svc" >/dev/null || { echo "칸 없음: point-dr-$svc — gcp-dr-standby apply 먼저"; exit 1; }
    aws secretsmanager get-secret-value --secret-id "point-prod/$svc" --query SecretString --output text \
      | jq -ec --arg url "$CLOUDSQL_URL" '.DB_URL = $url | del(.REDIS_HOST, .REDIS_PORT)' \
      | gcloud secrets versions add "point-dr-$svc" --data-file=- \
      || { echo "실패: $svc — 여기서 멈춤"; exit 1; }
    echo "등록: $svc"
  done
)
```

검증은 평문이 아닌 해시 비교로 수행한다 (동일 키 쌍·동일 비밀번호 여부).

```bash
# 서비스별 필수 키만 비교한다. 조회 실패 또는 빈 값은 "같음"이 아니라 "확인 실패"로 판정
check() {   # check <서비스> <키...>
  local svc=$1; shift
  local a g k va vg
  a=$(aws secretsmanager get-secret-value --secret-id "point-prod/$svc" --query SecretString --output text) || { echo "$svc AWS 조회 실패"; return; }
  g=$(gcloud secrets versions access latest --secret="point-dr-$svc") || { echo "$svc GCP 조회 실패"; return; }
  for k in "$@"; do
    va=$(jq -r --arg k "$k" '.[$k] // empty' <<<"$a"); vg=$(jq -r --arg k "$k" '.[$k] // empty' <<<"$g")
    if [ -z "$va" ] || [ -z "$vg" ]; then echo "$svc $k 확인 실패 (값 없음)"
    elif [ "$(sha256sum <<<"$va")" = "$(sha256sum <<<"$vg")" ]; then echo "$svc $k 같음"
    else echo "$svc $k 다름"; fi
  done
}
check db-migration  DB_USERNAME DB_PASSWORD
check user-service  DB_USERNAME DB_PASSWORD JWT_PRIVATE_KEY
check point-command DB_USERNAME DB_PASSWORD JWT_PUBLIC_KEY
check point-query   DB_USERNAME DB_PASSWORD JWT_PUBLIC_KEY
```

- 이전 버전은 확인 후 `gcloud secrets versions disable` 로 비활성화한다 (ESO 는 `latest` 를 조회).
- 클러스터 측 조회 구성: ClusterSecretStore `gcp-sm`(auth·projectID 미지정 — ESO 컨트롤러 KSA 의 Workload Identity 사용) + `overlays/gcp-dr/external-secrets.yaml` (#142). Failover 8단계에서 Secret 이 생성되지 않으면 `kubectl -n point get externalsecret` 의 상태(권한·항목명)를 우선 확인한다.

## 부록 A. 설계 근거 — Failover 절차 순서

- **단계 순서:** Cloud SQL 은 Private IP(`10.30.0.0/20`) 전용이므로 GitHub-hosted runner 에서 `psql` 로 접속할 수 없다. runner 는 GCP API(gcloud, Terraform)만 사용하고, SQL 이 필요한 6·7단계는 GKE 생성 직후 클러스터 내부(동일 VPC)의 일회성 Pod/Job 으로 실행한다. Gateway·maintenance 는 5단계 직후 생성되며(LB 생성 시작), `db-migration` Job 은 7단계(앱 계정 LOGIN) 전까지 접속 실패로 재시도한다(Job backoff + ArgoCD sync retry). 승격 후 Job 이 성공하면 user-service·point-command·point-query(wave 1)가 배포된다 (ADR-0024).
- **RPO 기록 시 유의 사항:** 장애 후 `now() - ts` 는 "장애 발생 후 경과 시간" 이며 RPO 가 아니다. 복제 지연(`replication_lag`)은 평시·훈련 지표로만 사용하고, 실제 RPO = (Main 중단 시각, AWS 기록으로 사후 확정) − `last_replicated_at` 으로 산정한다.
- **구독 해제를 승격 전에 완료하는 이유:** 구독이 남은 상태로 승격하면 AWS 복구 시점에 구독이 재연결되어 승격된 Cloud SQL 에 AWS 변경이 혼입된다. 실제 장애 시에는 EKS·VPN 이 중단되어 평시 경로(EKS 임시 파드)를 사용할 수 없으므로 해제는 DR 측 GKE 에서 수행한다 (ADR-0010). 이에 따라 승격 Job 은 구독 해제를 대기한다.
- **구독 해제 순서:** AWS 무응답 상태에서 즉시 `DROP SUBSCRIPTION` 을 실행하면 RDS 의 slot 삭제 시도로 인해 대기 상태에 빠진다. 반대로 훈련(클론) 시에는 RDS 가 정상이므로 **원본 구독이 사용하는 slot 이 삭제되어 평시 복제가 중단된다.** 따라서 항상 `slot_name = NONE` 으로 연결을 먼저 해제한다 (ADR-0020).
- **지갑 잔액 보정:** 논리 복제는 트랜잭션 단위로 적용되므로 원장과 지갑의 불일치가 발생하지 않는 것이 정상이다. `reconcile-wallet.sql` 은 안전장치로 유지하며, drift 발생 시 불일치 내역을 Failback 대사 자료로 보존한다 (훈련에서 drift 0 이 반복 확인되면 재검토).
