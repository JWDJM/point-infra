# DR Runbook — Failover / Failback

> **이 문서는 인프라를 처음 맡은 사람도 장애 때 혼자 따라 할 수 있게 쓴 절차서다.**
> 위에서 아래로 순서대로 읽고, 명령은 그대로 복사해 실행한다. `<...>` 는 실행할 때 채우는 값이다 (커밋·이슈·Slack 에 쓰지 않는다).
> 각 단계는 **실행 → 정상이면 보이는 것 → 아니면 할 일** 순서다. "정상이면 보이는 것"과 다르면 다음 단계로 넘어가지 말고 그 칸의 "아니면" 을 따른다.
> 시간은 모두 KST. 소요 시간은 2026-12-11 전체 훈련(FIS 리전 장애, #279) 실측값이다.
> 설계 근거(왜 이 순서인가)는 문서 끝 **부록 A** 에 있다. 장애 중에는 읽지 않아도 된다.

## 0. 처음 읽는 사람 · 준비 · 평시 점검

### 0-1. 한 장 요약

```
평시   사용자 → alliwant.store → AWS (ALB → EKS → RDS)
                                  │ 논리 복제 (VPN, 1초 안팎 지연)
                                  ▼
                        GCP standby: Cloud SQL (구독자), Static IP, 대시보드·알림   ← 항상 켜져 있음
장애   사용자 → alliwant.store → GCP (Global LB + Cloud Armor → GKE → Cloud SQL)   ← 장애 때만 만든다
```

- 평시 GCP 에는 **DB(Cloud SQL)와 IP 등 "불씨"만** 켜 둔다 (Pilot Light). 서버(GKE)는 장애가 나면 그때 만든다 → 약 7분 걸린다.
- DR 로 복구하는 기능: **로그인 · 잔액 조회 · 내역 조회 · 포인트 사용.** 출석·퀴즈 이벤트는 DR 중 "점검 중"(503)이다 (ADR-0004).
- 목표: 승인 후 **30분 안에** GCP 에서 서비스 정상 (RTO ≤ 30분), 잃는 데이터 **5초 이내** (RPO ≤ 5초). 실측 RTO 약 19분, RPO 약 0.8초 (부하 없음).

### 0-2. 용어

| 용어 | 뜻 |
|---|---|
| Failover | AWS → GCP 로 서비스를 옮기는 것 (§2) |
| Failback | 장애가 끝난 뒤 GCP → AWS 로 되돌리는 것 (§5) |
| RTO / RPO | 복구에 걸린 시간 / 잃어버린 데이터의 시간 폭 |
| standby / compute | GCP 의 상시 부분(`envs/gcp-dr-standby`) / 장애 때 만드는 부분(`envs/gcp-dr-compute` — GKE·ArgoCD) |
| 구독(subscription) · 슬롯(slot) | Cloud SQL 이 RDS 의 변경을 받아 오는 연결(`dr_subscription`). RDS 쪽 받는 자리가 슬롯. 슬롯이 남아 있는데 아무도 안 가져가면 RDS 디스크에 WAL 이 쌓인다 |
| 승격(promote) | Cloud SQL 을 "복제 받는 쪽"에서 "직접 쓰는 주 DB" 로 바꾸는 것 |
| 깃발(DNS flag) | GCS 에 있는 파일 하나(`aws` / `gcp`). 이 값으로 Route 53 이 AWS 와 GCP 중 어디로 보낼지 정한다 (§4) |
| IC | 장애 대응 총괄 (§1-1) |
| 등급 ①~⑥ | AGENTS.md §4.1 의 운영 작업 등급. ③ 은 이슈에 **사전 계획** 댓글을 먼저 남긴다 |

### 0-3. 준비물 — 평시에 미리 해 둔다 (장애 때 하면 늦다)

| 준비 | 확인 방법 | 없으면 |
|---|---|---|
| GitHub `JWDJM` 조직 멤버 + **`dr-production` 환경 Reviewer** (승인자) | 레포 Settings → Environments → dr-production | 관리자에게 요청 |
| GCP 프로젝트 접근 (GKE·Cloud SQL·Monitoring 보기, GKE 접속) | `gcloud projects list` 에 DR 프로젝트가 보인다 | 프로젝트 관리자에게 IAM 요청 |
| Cloud SQL 관리자 계정(`postgres`) 비밀번호 | 팀 비밀번호 보관 위치 (**확인 필요** — 레포에 두지 않는다) | 구독 해제(§2-3)를 못 한다 → 승격이 20분 뒤 실패 |
| 도구 설치 | 아래 명령이 모두 버전을 출력한다 | 설치 |
| 이 문서의 PDF 사본 (GitHub 가 안 열릴 때 대비) | 각자 PC 에 보관 | — |

```bash
# 도구 — Windows 는 Git Bash 에서 실행 (scripts/dr/*.sh 는 bash 스크립트)
gcloud --version                  # Google Cloud CLI
gke-gcloud-auth-plugin --version  # 없으면: gcloud components install gke-gcloud-auth-plugin
kubectl version --client
gh --version                      # GitHub CLI (gh auth login)
git clone https://github.com/JWDJM/point-infra.git   # 이미 있으면 git pull

# 로그인 (한 번만)
gcloud auth login
gcloud config set project <GCP 프로젝트 ID>    # 값: GitHub 레포 Variables 의 GCP_PROJECT_ID
```

**접속 확인 (월 1회 §0-5 점검 때 같이):**

```bash
gcloud sql instances list --format="table(name,state)"      # point-dr-pg  RUNNABLE
gcloud compute addresses list --global --format="table(name,status)"   # dr-ingress-ip
gcloud container clusters list                               # 평시에는 비어 있는 것이 정상
```

### 0-4. 어디를 보는가 (북마크해 둔다)

| 무엇 | 어디 | 언제 |
|---|---|---|
| 장애 알림 | Slack `#point-alert` + DR 알림 메일 | 항상. **AWS 장애 때는 AWS 쪽 알림이 안 올 수 있다 → GCP 쪽 알림(제목에 `[P1]`·`[P2]`, §1-2)을 기준으로 본다** |
| 평시 상황판 | GCP 콘솔 → Monitoring → Dashboards → **"Point DR - 평시 상황판 (standby)"** | 판정(§1) — 복제·VPN·Cloud SQL |
| 운영 상황판 | 같은 곳 → **"Point DR - 운영 상황판 (전환 후)"** | Failover 후(§3). 평시에는 비어 있는 칸이 있는 것이 정상 |
| Failover 실행·진행 | GitHub → point-infra → Actions → **dr-failover** | §2 |
| Failback 실행 | Actions → **dr-failback** | §5 |
| 기록 | 그 장애·훈련의 GitHub 이슈 (없으면 먼저 만든다) | 계속 |

### 0-5. 평시 점검 (월 1회, Ops)

| # | 확인 | 방법 | 정상 |
|---|---|---|---|
| 1 | 복제가 돌고 있다 | 평시 상황판 "복제 신호(commit/s)", "복제 구독 세션" | 초록. 복제 구독 세션 ≥ 1 |
| 2 | RDS 슬롯이 쌓이지 않는다 | AWS CloudWatch → RDS `point-prod-pg` → `OldestReplicationSlotLag` | 수 MB 이하. **GB 단위로 늘고 있으면** 구독이 끊긴 것 → §5 1단계의 슬롯 정리·재구독 필요 |
| 3 | VPN 터널 4개 | 평시 상황판 "VPN UP" | 4 |
| 4 | 이미지가 GCP 에도 있다 | Artifact Registry `point-apps` 에 user-service·point-command·point-query·db-migration·web 최신 태그 (ECR 과 같은 태그) | 같다 |
| 5 | DR 시크릿이 AWS 와 같다 | §6 의 해시 비교 | 모두 "같음" |
| 6 | 구독 해제 준비 | Cloud SQL 에 `scripts/dr/promote-prep.sql` 적용됨 (재구독할 때마다 다시 적용) — `point_migrator` 에 앱 계정 LOGIN 전환 권한 | 적용 기록이 이슈에 있다 |
| 7 | 스모크 테스트 계정 | `DR_SMOKE_EMAIL` 계정이 **AWS prod 에 가입돼 있다** (복제로 Cloud SQL 에도 생긴다) | 있다. DR 에서 새로 가입한 계정은 리셋 때 지워진다 |
| 8 | DNS 대기 | Route 53 `alliwant.store` Secondary 레코드 = `dr-ingress-ip`, 깃발 값 `aws` | 맞다 |
| 9 | 로그 이관 준비 (#448) | GitHub environment `dr-archive-export`, Variable `GCP_DR_ARCHIVE_SA`, Secret `AWS_DR_ARCHIVE_ROLE_ARN` | 있다 |
| 10 | 연락망 | §1-1 역할의 정·부 담당자 | 최신 |

## 1. 장애 선언 기준

> 원칙: DR 가동은 **사람의 감이 아니라 아래 신호와 조건**으로 정한다. 조건이 충족되면 선언하고, 충족되지 않으면 선언하지 않는다.

### 1-1. 역할

| 역할 | 하는 일 |
|---|---|
| **IC** (Incident Commander, 장애 대응 총괄) | 신호 확인, 장애 위치 판별, DR 선언, 단계 진행 지휘, 중단 판단. **직접 조치하지 않는다** |
| 승인자 | `dr-production` 환경 승인 (ADR-0011). IC 와 다른 사람 |
| 운영자 (Ops) | 워크플로 실행·관찰, 구독 해제(§2-3) 같은 수동 단계 |
| 기록자 | 시각·신호 값·결정을 장애 채널과 이슈에 기록 (1-5 양식) |

- 정 담당자가 **15분 안에** 응답하지 않으면 부 담당자가 맡는다.

### 1-2. 판정 신호

AWS 장애 중에는 AWS 경로 알림이 늦거나 오지 않을 수 있다 → **GCP 경로 알림을 기준으로 판단한다.** AWS 장애 공지는 늦게 올라오는 경우가 많으므로, 공지가 없다고 판정을 미루지 않는다.

| 신호 | 경로 | 실패 조건 | 알림 (Slack·메일 제목) | 뜻 | 상태 |
|---|---|---|---|---|---|
| 외부 접속 확인 (Uptime Check `point-site-health`, `/api/health`, 서울·오레곤·유럽) | GCP | 2개 이상 지역 3분 연속 실패 | `[P1] 서비스 외부 접속 실패 — 2개 이상 지역 3분` | 바깥에서 서비스에 접속이 안 된다 | 구축 (#303) |
| ALB 직접 확인 | AWS | 3분 연속 응답 없음 | 없음 — 아래 명령으로 직접 확인 | AWS 로드밸런서·앱이 응답하지 않는다 | 구축 전 (지금 Route 53 헬스체크는 DR 깃발용, §4) |
| ALB 오류율 | AWS | 5xx 급증 | AWS CloudWatch 알람 (#404) | 앱이 오류를 내거나 모두 내려갔다 | 구축 — AWS 경로라 리전 장애 때는 안 올 수 있다 |
| 헬스체크 DB 항목 | 위 응답 내용 | DB 항목만 DOWN | — | 앱은 살아 있고 DB 연결이 안 된다 | - |
| 복제 신호 (Cloud SQL `point` DB 쓰기량) | GCP | 2분 이상 commit/s < 0.2 | `[P1] DR 복제 멈춤 — Cloud SQL point DB commit 2분 정지` | AWS → GCP 복제가 멈췄다 | 구축 (#303) |
| VPN 터널 | GCP | 4개 모두 Down 3분 | `[P2] DR VPN 터널 전부 끊김 — 3분` | 두 클라우드 사이 네트워크가 끊겼다 | 구축 (#303) |
| AWS Health 이벤트 (서울: EC2·EKS·ELB·RDS·ElastiCache) | AWS | 이벤트 발생 | — AWS Health Dashboard 직접 확인 | AWS 가 장애를 공식 인정했다 | 구축 전 |

```bash
# ALB 직접 확인 — 응답 코드와 시간. 000 또는 timeout 이면 실패
curl -s -o /dev/null -w "%{http_code} %{time_total}s\n" --max-time 10 https://alliwant.store/api/health
```

> 평시 상황판의 "복제 신호"·"복제 구독 세션" 카드는 **승격한 뒤에는 빨간색이 정상**이다 (더 이상 복제를 받지 않음).

### 1-3. 장애 위치 판별 (✕ 실패, ○ 정상, - 무관)

| 판정 | 외부 접속 | ALB 직접 | ALB 오류 | DB 항목 | 복제 신호 | VPN | 할 일 |
|---|---|---|---|---|---|---|---|
| **AWS 리전 장애** | ✕ | ✕ | ✕ 또는 지표 없음 | - | ✕ | ✕ | **1-4 조건 판정** |
| 앱 장애 | ✕ | ✕ | ✕ | - | ○ | ○ | 최근 배포 확인 → ArgoCD 롤백 |
| RDS 장애 | ✕ | ✕ | ✕ | ✕ | ✕ | ○ | RDS Multi-AZ 장애조치 완료 대기·확인 |
| 도메인(DNS) 문제 | ✕ | ○ | ○ | ○ | ○ | ○ | DNS 레코드·설정 확인 |
| 복제 경로만 정지 | ○ | ○ | ○ | ○ | ✕ | ✕ 또는 ○ | P1: VPN·구독 복구. **DR 가동 안 함** |
| 감시 쪽 문제 | 1개 지역만 ✕ | ○ | ○ | ○ | ○ | ○ | 관찰 계속 |

### 1-4. 가동 조건 — 아래 **모두** 충족 시 선언

1. 외부 접속 확인(2개 이상 지역)과 ALB 직접 확인이 **둘 다** 실패한다.
2. 1-3 판정이 **AWS 리전 장애**다.
3. 첫 실패 시각(**T0**)부터 **15분** 동안 1번 상태가 계속된다. 중간에 회복되면 T0 를 다시 잡는다.
4. 아래 제외 상황에 해당하지 않는다.

| 제외 상황 | 대신 할 일 |
|---|---|
| **직전 변경**: T0 전 30분 안에 배포·인프라 변경이 있었다 (ArgoCD 동기화 이력, Terraform apply 이력) | 먼저 롤백. 롤백 후 10분 안에 회복되지 않으면 제외를 풀고 3번을 다시 판정 |
| **외부 접속만 실패**: ALB 직접 확인은 정상 | 1-3 의 도메인(DNS) 문제 또는 감시 쪽 문제로 처리 |
| **데이터 오류**: 잘못된 삭제·수정 | RDS 시점 복구(PITR). DR 로 해결되지 않는다 (오류도 그대로 복제됨) |

- **단축:** AWS Health 이벤트가 있으면 3번의 15분을 **5분**으로 줄인다.
- **예외 결정:** 조건과 다르게 결정하려면 IC 와 승인자가 함께 동의하고, 사유를 1-5 기록에 남긴다.

### 1-5. 선언 기록 (기록자, 장애 채널에 게시)

```
[DR 선언] 시각 HH:MM KST  IC ___  승인자 ___
T0 HH:MM KST (경과 __분)
외부 접속 실패 지역 __/3, ALB 직접 확인 실패 (HH:MM~)
판정: AWS 리전 장애 — 복제 신호 __, VPN __, ALB 오류 __
직전 30분 변경: 없음 (ArgoCD/Terraform 이력 확인)
AWS 장애 공지: 있음 / 없음
모드: 실전 / 훈련
```
이 기록의 첫 줄을 `dr-failover.yml` 실행 시 `reason` 입력에 그대로 쓴다.

## 2. Failover 절차

> 전체 흐름: **실행(1분) → 승인 → GKE 생성(약 7분) → RPO 기록(약 1분) → 구독 해제 (사람, 1분) → 승격(10초) → 앱 Ready → DNS 전환(약 2분) → 외부 접속 확인(약 2분) → 스모크**
> 2026-12-11 실측: 선언·실행까지 4분 30초, 실행부터 외부 접속 정상까지 약 15분.

### 2-1. 워크플로 실행 (운영자) · 승인 (승인자)

1. GitHub → point-infra → **Actions → dr-failover → Run workflow** (브랜치 `main`)
    - `reason`: 1-5 기록의 첫 줄
    - `drill`: **실전이면 체크 해제(false)**. 체크(true) 하면 훈련 모드 — 실 DB 대신 복제본(클론)을 쓰고 DNS 를 바꾸지 않는다
2. 승인자: 실행 화면의 **Review deployments → dr-production → Approve**
3. 기록자: 승인 시각 기록 (RTO 기준점)

명령으로 하려면: `gh workflow run dr-failover.yml -R JWDJM/point-infra --ref main -f reason="<1-5 첫 줄>" -f drill=false`

### 2-2. 단계별 확인 — 워크플로 화면에서 각 단계가 초록이 되는지 본다

| # | 워크플로 단계 | 실측 소요 | 정상이면 보이는 것 | 아니면 할 일 |
|---|---|---|---|---|
| 3 | `[3] Cloud SQL 준비` | 수 초 | 로그 `state=RUNNABLE` | Cloud SQL 이 RUNNABLE 이 아니다 → GCP 콘솔 Cloud SQL `point-dr-pg` 상태 확인. 유지보수 중이면 끝날 때까지 기다렸다가 Re-run |
| 4-5 | `[4-5] GKE + ArgoCD 생성` | 약 7분 | `Apply complete!` | 같은 워크플로를 **Re-run failed jobs** 1회 (Terraform 은 이미 만든 것은 건너뛴다). 또 실패하면 오류 문구를 IC 에 보고하고 장애 이슈에 붙인다 |
| 6 | `[6] 마지막 복제 시각 기록` | 약 1분 | `last_replicated_at` 값 출력 | 값을 못 얻어도 기록만 하고 진행해도 된다 (RPO 는 사후 계산 가능) |
| 7 | `[7] Cloud SQL 승격` | 대기 + 10초 | 요약(Summary)에 **"⏸ 구독 해제 대기"** 가 뜬다 → **§2-3 을 바로 한다** → 로그 `[gate]` 통과, 앱 계정 LOGIN, drift 건수 | 20분(`DR_SUB_WAIT`) 안에 구독이 없어지지 않으면 승격이 중단된다 → §2-3 을 끝낸 뒤 Re-run failed jobs |
| 8 | `[8] ... Ready 대기` | 수 초~3분 | 3개 서비스 rollout 완료 | `kubectl -n point get pods` 로 상태 확인 (§3-2). `ImagePullBackOff` = 이미지 없음(§0-5 4번), `CreateContainerConfigError` = 시크릿 없음(§6) |
| 9 | `[9] DNS 전환` | 약 2분 | 로그에 GCP IP 로 바뀐 결과 | §4. 수동: `./scripts/dr/switch-dns.sh to-gcp` |
| 10 | `[10] 스모크 테스트` | — | 로그인·잔액·내역 200, 이벤트 503 | **지금은 실패하는 것이 알려진 문제다** — DNS 전환 직후 1~2분은 GCP LB 인증서·라우팅이 퍼지는 중이라 TLS 오류·404 가 난다. §2-4 로 직접 확인한다 |

### 2-3. 구독 해제 (운영자, 등급 ③) — 7단계에서 요약에 "구독 해제 대기" 가 뜨면 바로

Cloud SQL 은 일반 계정으로 복제 구독을 지울 수 없어서(ADR-0029) 사람이 관리자 계정으로 지운다. 지우지 않으면 승격이 시작되지 않는다.

```bash
cd point-infra && git pull
gcloud auth login                     # 이미 했으면 생략
./scripts/dr/teardown-subscription.sh
```

1. 스크립트가 GKE 접속 정보를 받고 임시 파드(`dr-sub-teardown`)를 띄운다.
2. **`Password:` 가 화면에 안 보여도** Cloud SQL `postgres` 비밀번호를 입력하고 Enter. (명령줄에 비밀번호를 쓰지 않는다)
3. 정상이면 마지막에 `remaining_subscriptions = 0` 이 나오고 파드는 자동으로 지워진다. 실측 33초.
4. 워크플로 7단계 로그가 `[gate]` 대기를 끝내고 승격으로 넘어가는지 본다 (최대 1분).
5. 기록자: 시각·결과를 장애 이슈에 댓글로 (AGENTS §4.1 ③ 사후 기록).

| 증상 | 할 일 |
|---|---|
| `클러스터 point-dr-gke 를 찾을 수 없다` | 4-5 단계가 아직 안 끝났다. 끝난 뒤 다시 실행 |
| `password authentication failed` | 비밀번호 오타. 다시 실행 |
| `subscription "dr_subscription" does not exist` | 이미 지워졌다. 워크플로가 넘어가는지만 확인 |
| 파드가 안 지워지고 남았다 | `kubectl -n point delete pod dr-sub-teardown` |

### 2-4. 외부 접속 확인 · 스모크 (운영자)

DNS 전환 뒤 **약 2분** 기다렸다가:

```bash
curl -s -o /dev/null -w "%{http_code}\n" https://alliwant.store/              # 200
curl -s -o /dev/null -w "%{http_code}\n" https://alliwant.store/api/health    # 200
curl -s -o /dev/null -w "%{http_code}\n" https://alliwant.store/api/events/attendance   # 503 (이벤트는 DR 중 점검, 정상)
```

- 200 이 나오면 브라우저로 **로그인 → 잔액 → 내역** 을 직접 확인한다.
- 스모크 스크립트를 다시 돌리려면 워크플로의 `[10]` 만 Re-run 하거나, 로컬에서 `DR_BASE_URL=https://alliwant.store SMOKE_EMAIL=<계정> SMOKE_PASSWORD=<비밀번호> ./scripts/dr/smoke-test.sh` (비밀번호는 셸 기록에 남지 않게 `read -s SMOKE_PASSWORD` 로 넣는다).
- 로그인이 **401** 이면 스모크 계정이 Cloud SQL 에 없는 것이다 (§0-5 7번). 서비스 장애가 아니다.
- 5분이 지나도 `/` 가 200 이 아니면 §3-2 로 파드·Gateway 상태를 본다.

### 2-5. 공지 · 완료 기록

- 공지: 이벤트 점검 공지, 상태 페이지. **"이벤트 보상은 서비스 정상화 후 지급"** (미반영 당첨은 Failback 6단계에서 반영, ADR-0018)
- 완료 기록 (기록자, 장애 이슈): 승인 시각, 각 단계 소요 시간, 외부 접속 정상 시각, 최종 RTO, `last_replicated_at`(RPO 근거) → 훈련이면 `dr-drill-plan.md` 결과 표에도
- **RPO 계산:** 장애 후 `now() - ts` 는 "장애 발생 후 경과 시간" 이지 RPO 가 아니다. 실제 RPO = (AWS 중단 시각 T0, AWS 기록으로 사후 확정) − `last_replicated_at`.

## 3. 전환 중 운영 (DR 상태로 서비스하는 동안)

### 3-1. 상황판 — GCP 콘솔 → Monitoring → Dashboards → "Point DR - 운영 상황판 (전환 후)"

위에서 아래, 왼쪽에서 오른쪽(Z 순서)으로 본다.

| 순서 | 칸 | 정상 | 이상이면 |
|---|---|---|---|
| ① | 외부 접속 성공 %, 열린 알림 | 100%, 열린 알림 없음 | §2-4 확인, 알림 내용 확인 |
| ② | 5xx %, p95 응답 시간, 응답 코드별 요청 수 | 5xx 0% 근처, p95 수십 ms | 3번에서 원인 서비스 찾기 |
| ③ | 파드 CPU·메모리·재시작, 노드 CPU | 재시작 0, 노드 CPU 여유 | 재시작 → `kubectl -n point describe pod <이름>` 의 Last State |
| ④ | Cloud SQL CPU·디스크 %, DB 세션 종류, commit/s | CPU·디스크 80% 미만 | 디스크 80% 초과 알림(`[P2]`)이 오면 디스크 늘리기 검토 |

### 3-2. 클러스터 접속 · 상태 보기 (읽기만, 등급 ①)

```bash
gcloud container clusters get-credentials point-dr-gke --location=<존, 예: asia-northeast3-a> --dns-endpoint
kubectl -n point get pods                      # 전부 Running (db-migration 은 Completed)
kubectl -n point get gateway,httproute         # gateway PROGRAMMED True
kubectl -n point get gcpbackendpolicy          # 5개 모두 Attached (Cloud Armor 연결)
kubectl -n point logs deploy/point-query --tail=50
```

> 조회만 한다. `kubectl apply/delete/edit/scale` 은 하지 않는다 (AGENTS §4.1 ④ — 바꿀 것은 Git → ArgoCD).

### 3-3. ArgoCD 화면 (선택)

DR 의 ArgoCD 는 인터넷에 노출하지 않는다 (AWS 처럼 IP 로 막을 장치가 없다). 자기 PC 에서 port-forward 로 연다.

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo   # 비밀번호 (화면에만)
kubectl -n argocd port-forward svc/argocd-server 18443:443
```

- 브라우저 **https://localhost:18443** (http 가 아니다). 인증서 경고는 "고급 → 계속". 아이디 `admin`.
- 클러스터를 새로 만들 때마다 비밀번호가 바뀐다.
- Cloud Shell 의 웹 미리보기로는 열리지 않는다 (ArgoCD 가 HTTP 를 HTTPS 로 돌려보낸다).

### 3-4. 로그 · 보안 차단 확인 — GCP 콘솔 → Logging → 로그 탐색기

| 보고 싶은 것 | 쿼리 |
|---|---|
| 앱 오류 | `resource.type="k8s_container" AND resource.labels.namespace_name="point" AND severity>=ERROR` |
| LB 요청 중 실패 | `resource.type="http_load_balancer" AND httpRequest.status>=500` |
| 응답 전에 끊긴 요청 | `resource.type="http_load_balancer" AND jsonPayload.statusDetails="client_disconnected_before_any_response"` |
| Cloud Armor 가 막은 요청 | `resource.type="http_load_balancer" AND jsonPayload.enforcedSecurityPolicy.outcome="DENY"` |
| Cloud Armor 가 막을 뻔한 요청 (preview) | `resource.type="http_load_balancer" AND jsonPayload.previewSecurityPolicy.outcome="DENY"` |
| DB 연결 한도 초과 | `resource.type="cloudsql_database" AND textPayload:"remaining connection slots"` |

- Cloud Armor 정책은 `point-dr-armor` (`envs/gcp-dr-standby/cloud-armor.tf`, #230). 정상 사용자가 막히면 로그의 규칙(priority)을 확인하고 IC 에 보고한다 — 규칙 변경은 PR → CI.

### 3-5. 용량 한계 — 알고 있어야 하는 것

- 2026-12-11 DR 부하 테스트(#452): 조회 약 **600 RPS 까지 p95 10ms 대**. 그 이상에서 point-query 가 늘어나며 Cloud SQL 연결 한도(`max_connections` 100)에 닿아 응답이 끊겼다.
- 조치 (#489): DR 앱 DB 연결 수를 파드당 5개로 줄이고 point-query 최대 파드를 14개로 늘렸다. 재측정 결과와 노드 수는 #489 를 본다.
- DB 연결 한도 초과 로그(§3-4)가 보이면 IC 에 보고한다.

### 3-6. DR 중 하지 않는 것

- event-service 를 DR 에 올리지 않는다 (ADR-0004).
- AWS 가 살아나도 **Failback 절차(§5) 없이 DNS 를 AWS 로 되돌리지 않는다** — DR 기간에 GCP 에 쓴 데이터가 AWS 에 없다.
- AWS 의 보상 Stream consumer(point-command) 를 켜지 않는다 (§5 1단계).
- 콘솔에서 리소스를 직접 고치지 않는다 (AGENTS §4.1 ④).

## 4. DNS 전환 시나리오 (ADR-0016, Proposed)

| 장애 범위 | 전환 방법 | 비고 |
|---|---|---|
| (A) AWS 서울 리전(`ap-northeast-2`) 단일 리전 장애 | Route 53 Failover 레코드. Health Check 는 글로벌 데이터 플레인에서 동작하므로 리전 장애에도 판정·응답은 유지된다. 승인 기반(ADR-0011) 전환은 Primary Health Check 를 Invert 하거나, GCP 쪽에 둔 "전환 플래그" 엔드포인트를 Health Check 대상으로 삼아 GCP 에서 플래그를 바꾼다 | TTL 60s, 약 1~2분 |
| (B) AWS 글로벌 컨트롤 플레인(Route 53 API, IAM) 장애 | Route 53 API 를 호출하지 않는 방식이어야 한다: ① 위 "GCP 전환 플래그" Health Check (데이터 플레인만 사용), ② AWS 외부의 독립 권한 DNS(예: Cloudflare)를 앞단에 두거나 Route 53 과 Secondary DNS 를 병행 | 방식 확정은 ADR-0016 |
| ✗ 도메인 등록기관에서 NS 변경 | 사용하지 않는다 | TLD 의 NS TTL(보통 24~48시간) 때문에 RTO 30분 달성 불가 |

- (A) 구현 (#279): `global/aws/dns` 의 `dr_dns_failover_enabled = true` 면 prod 주소가 Failover 레코드(Primary = AWS ALB, Secondary = `dr-ingress-ip`)가 된다. Primary 헬스체크 `point-dr-dns-flag` 는 GCP 공개 객체 `gs://point-platform-dr-dns-flag/dr-flag` 내용이 `aws` 일 때만 정상.
- `switch-dns.sh to-gcp` 는 깃발을 `gcp` 로 바꾸고(gcloud, AWS API 없음) `alliwant.store` 가 `dr-ingress-ip` 로 풀릴 때까지 기다린다 (헬스체크 30초 × 3 + TTL 60초, 보통 2~3분). Failback 은 `to-aws`.
- ⚠️ 깃발 버킷·객체를 지우면 헬스체크가 실패해 prod 가 DR 로 넘어간다 (버킷 `prevent_destroy`).

## 5. Failback 절차 (계획된 점검)

| # | 단계 | 비고 |
|---|---|---|
| 1 | AWS 정상화 확인, `envs/aws-prod/*` plan 무변경 확인 | ⚠️ AWS 가 살아나도 **AWS 의 보상 Stream consumer(point-command)는 0 으로 축소(또는 `REWARD_STREAM_ENABLED=false`)한 채 유지** — DR 기간 쓰기가 없는 RDS 에 consumer 가 먼저 지급하면 동기화와 충돌한다 (ADR-0018). RDS 에 남은 slot `dr_subscription` 을 지운다 (그대로 두면 WAL 이 계속 쌓인다, ADR-0020) |
| 2 | RDS를 Cloud SQL 최신 상태로 동기화 | 방법 A: 역방향 논리 복제 (Cloud SQL PUBLICATION → RDS SUBSCRIPTION) / 방법 B: 점검 중 덤프·복원. ⚠️ RDS 에만 커밋된 행(복제 지연분)이 있으면 방법 A 는 고유키 충돌로 apply 가 멈춘다 → 구독 전에 미복제 행을 따로 빼 둔다 (원장은 `idempotency_key` 기준). 다시 지급하는 건 6-1 되감기로 처리 (ADR-0020) |
| 3 | 점검 시작 — GCP 쓰기 중단 (maintenance 모드) | 쓰기 동결 |
| 4 | 최종 동기화 + 행 수/체크섬 검증 | |
| 5 | DNS를 AWS로 전환 | |
| 6-1 | consumer group `point-ledger` 위치 되감기 (consumer 정지 상태에서) | 보상 Stream 마다 `XGROUP SETID <stream> point-ledger <last_replicated_at − 여유(ms), Failover 6단계 기록값>-0` (대상: `reward:streams` 에 등록된 퀴즈 Stream + 해당 기간 `attendance:{yyyyMMdd}:rewards`). Stream ID 가 밀리초 타임스탬프라 시각으로 되감을 수 있다. RDS 에만 있던 지급이 2단계 동기화로 지워졌어도 다시 채워진다. 이미 있는 건은 멱등키로 무시 (ADR-0019) |
| 6-2 | Stream consumer 재개 (AWS point-command 스케일 원복) → 미반영 reward 처리 (멱등) | 퀴즈 당첨도 즉시 지급 (ADR-0018) — DR 중 일부만 지급된 이벤트가 여기서 채워진다. pending 0 까지 대기 |
| 6-3 | DLQ(`reward:dlq` Stream) 확인·재처리 | |
| 6-4 | 대사: 이벤트별 Redis 당첨자 Set ↔ 원장(`source=EVENT, reference_id=eventId`) | 차이 = 누락 → Stream 에 재등록. Set 과 Stream 이 같은 ElastiCache 에 있어 Redis 소실 시 복원 불가 (ADR-0019). 대사 배치 미구현 (ADR-0018 후속) → 수동 쿼리 |
| 6-5 | 장애 시점에 열려 있던 이벤트를 닫은 뒤 event-service 재개 | Failback 후 새 참여 방지 |
| 7 | 정방향 복제 재구성 | 역방향 구독(RDS)·발행(Cloud SQL) 제거 → Cloud SQL 대상 테이블을 비운 뒤 `cdc/subscription.sql` 로 재구독 (초기 복사, RDS 에 slot 재생성). 명령은 §5-2 의 3~4단계와 같다 — 비복제 테이블 `users.refresh_token` 도 함께 비워야 한다 |
| 8 | `terraform destroy envs/gcp-dr-compute` | 비용 원복 |
| 8-1 | DR 기간 로그 이관 — GCS → S3 (#448) | `gh workflow run dr-archive-export.yml -R JWDJM/point-infra -f start_date=<DR 시작일 KST> -f end_date=<Failback 완료일 KST> -f issue=<DR 기록 이슈>` → environment `dr-archive-export` 승인. 결과(파일 수·sha256 대조)가 이슈 댓글로 남는다. GCS 아카이브는 60일 뒤 삭제되므로 그 전에 실행 — DR 이 길어지면 `envs/gcp-dr-standby/dr-obs-archive.tf` 의 `age` 를 늘려 apply. GCS 아카이브는 standby 에 있어 8단계 destroy 와 무관 |
| 9 | Postmortem 작성 | |

> **지급 원칙 (ADR-0018):** DB 에 반영된 지급은 유지하고, 반영되지 않은 지급만 AWS Redis Stream 에 남은 항목으로 반영한다. 경계 조건 세 가지 — ① RDS 에만 커밋된 원장(복제 지연)은 Stream 에서 이미 `XACK` 돼 2단계 동기화로 지워지면 다시 오지 않는다 → 6-1 위치 되감기 ② DR 기간이 Stream 보존 기간(7일, `XTRIM MINID`)을 넘기면 항목이 정리된다 → 정리 작업을 멈추거나 만료 전 백업 ③ ElastiCache 까지 소실되면 미반영 명단은 복원할 수 없다 (ADR-0019).

### 5-1. DR 기간 로그 조회 — Athena (#455)

8-1 로 이관한 로그를 S3 에서 바로 SQL 로 조회한다. Athena 콘솔 → 워크그룹 `point-prod-dr-archive` → 데이터베이스 `point_prod_dr_archive`, 테이블 `gcp_logs`.

- **`log` 조건은 필수다** (partition projection `injected`). 값은 S3 `gcp-logs/` 아래 폴더 이름 — 예: `cloudsql.googleapis.com/postgres.log`, `stdout`, `stderr`
- `dt` 는 UTC 날짜 `yyyy/MM/dd` — KST 기간이면 시작일 하루 전부터 넣는다
- 쿼리 한 번에 10GB 까지만 스캔한다 (워크그룹 한도). 결과는 30일 뒤 지워진다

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

### 5-2. 훈련 뒤 리셋 — GCP 쪽 데이터를 버리고 평소 상태로 되돌리기

#### 이게 뭔가 (먼저 읽는다)

평소에는 **AWS 의 DB(RDS)가 원본**이고, **GCP 의 DB(Cloud SQL)는 그걸 실시간으로 따라 적는 복사본**이다. 훈련(Failover)을 하면 이 관계를 끊고 GCP 를 원본처럼 쓴다. 훈련이 끝나면 다시 "AWS 원본 → GCP 복사본" 관계로 돌려 놔야 다음 장애 때 GCP 로 넘어갈 수 있다.

리셋은 **GCP 쪽에 훈련 중 쌓인 데이터를 버리고, 복사본을 처음부터 다시 받는 것**이다. 비유하면 "노트를 다 지우고 원본 책을 처음부터 다시 베끼게 한다".

- **언제 쓰나:** 훈련·부하 테스트처럼 GCP 에 쌓인 데이터가 테스트용이라 버려도 될 때
- **언제 쓰면 안 되나:** **실제 장애 뒤**. 그때는 GCP 에 진짜 고객 데이터가 쌓였으니 버리면 안 된다 → 위 §5 Failback (GCP 데이터를 AWS 로 가져오는 절차)
- **누가:** 운영자 1명 + 확인해 줄 사람 1명. 등급 ③ (데이터 작업) → **시작 전에** DR 기록 이슈에 "언제·무엇을 할지" 댓글, **끝난 뒤** 결과 댓글
- **얼마나:** 20~30분
- **시작 조건:** 사이트가 이미 AWS 로 돌아와 있다 (DNS 깃발이 `aws`, `switch-dns.sh to-aws` 완료). **부하 테스트 중이 아니다** (4단계가 AWS DB 를 많이 읽는다)

#### 이 절에서 쓰는 말

| 말 | 쉬운 뜻 |
|---|---|
| 복제 | AWS DB 에 생긴 변경을 GCP DB 가 따라 적는 것 |
| 구독 (subscription) | GCP DB 가 "AWS DB 의 변경을 계속 보내 줘" 하고 걸어 둔 연결 |
| 슬롯 (slot) | AWS DB 쪽의 "GCP 가 여기까지 읽어 갔다" 책갈피. **책갈피가 남아 있는데 아무도 안 읽어 가면**, AWS DB 는 아직 안 읽힌 변경 기록을 지우지 못하고 계속 쌓아서 **디스크가 찬다** |
| 변경 기록 (WAL) | DB 가 바뀐 내용을 순서대로 적어 두는 일지. 복제는 이 일지를 읽어서 한다 |
| 앱 계정 잠금 (NOLOGIN) | 서비스 프로그램이 GCP DB 에 로그인하지 못하게 막는 것. 평소 GCP DB 에는 복제만 써야 하기 때문 |
| 테이블 비우기 (TRUNCATE) | 표의 내용을 한 번에 전부 지우는 명령. 표 자체(칸 구조)는 남는다 |
| 연결된 표 (FK, 외래 키) | "이 표의 행은 저 표의 행을 가리킨다" 는 연결. 가리킴을 받는 표만 비우려 하면 DB 가 거부한다 → 연결된 표를 **같은 명령에 함께** 넣어야 한다 |
| 초기 복사 | 구독을 새로 걸 때 AWS DB 의 내용을 처음부터 통째로 한 번 베끼는 것. 그다음부터는 바뀐 것만 따라 적는다 |
| heartbeat | AWS DB 가 1초마다 "지금 시각" 을 적는 작은 표. GCP 에서 이 시각을 보면 복사본이 몇 초 늦는지 안다 |
| 임시 psql 파드 | DB 에 접속하는 명령 도구(psql)만 든 일회용 컨테이너. 쓰고 바로 지운다 |
| 작업 서버 | AWS 안에 있는 공용 운영 PC (SSM 으로 접속). 여기서는 AWS DB 와 GCP DB 둘 다 닿는다 |

#### 전체 순서 한눈에

| # | 무엇을 | 왜 | 끝났다는 표시 |
|---|---|---|---|
| 0 | (선택) 버릴 데이터 세어 두기 | 무엇을 버렸는지 기록이 남는다 | 이슈에 건수 댓글 |
| 1 | GCP 서비스 서버(GKE) 삭제 | 훈련 때 만든 서버를 지워 비용을 원래대로 | 워크플로 초록, 클러스터 목록이 비어 있음 |
| 2 | AWS DB 의 책갈피(슬롯) 삭제 | 안 지우면 AWS DB 디스크가 찬다 | 슬롯 개수 0 |
| 3 | GCP DB: 앱 계정 잠금 + 표 비우기 | 훈련 중 쌓인 데이터를 버리고, 아무도 못 쓰게 막는다 | 오류 없이 `TRUNCATE TABLE` |
| 4 | GCP DB: 구독 다시 걸기 + 승격 권한 다시 주기 | AWS 를 처음부터 다시 베끼기 시작한다 | `CREATE SUBSCRIPTION` |
| 5 | 잘 따라오는지 확인 | | 아래 기준 3개 통과 |
| 6 | 양쪽 데이터가 같은지 확인 | | 두 결과가 같다 |
| 7 | 임시 파드 삭제, 이슈에 결과 기록 | | |

> ⚠️ **2단계(책갈피 삭제)는 1단계 끝나면 바로 한다.** 2026-12-10 에 13시간 방치했더니 AWS DB 에 약 10GB 가 쌓였다.
>
> ⚠️ **2단계까지 하고 3~4단계를 못 한 채 멈추면:** 디스크는 안전하지만 **다시 구독할 때까지 DR 이 안 된다** (GCP 복사본이 AWS 를 따라오지 않는다). 그 상태라는 걸 이슈에 꼭 남기고, 다음 날 3단계부터 이어서 한다.

#### 준비 — 접속 주소 두 개 알아 두기

로컬 PC(또는 Cloud Shell)에서 조회한다. **이 값은 이슈·커밋에 쓰지 않는다** (공개 저장소).
```bash
# GCP DB 주소 — 결과 중 PRIVATE 옆의 IP
gcloud sql instances describe point-dr-pg --format="value(ipAddresses[].ipAddress,ipAddresses[].type)"
# AWS DB 주소
aws rds describe-db-instances --db-instance-identifier point-prod-pg --query 'DBInstances[0].Endpoint.Address' --output text
```
아래 명령의 `<GCP DB 주소>`·`<AWS DB 주소>` 를 이 값으로 바꿔 넣는다. 비밀번호 두 개(`postgres`, `dr_replicator`)는 팀 비밀번호 보관 위치에서 확인한다 — **화면에 띄우지 말고 입력할 때만 붙여 넣는다.**

#### 1단계 — GCP 서비스 서버 삭제 (GitHub, 5~10분)

1. GitHub → point-infra → Actions → **dr-failback** → Run workflow → 단계 `teardown-compute` → 실행
2. 승인 요청이 오면 승인자가 승인
3. 끝나면 로그 마지막에 `Destroy complete!` 가 있는지 본다
4. 확인 (Cloud Shell): `gcloud container clusters list` → **아무것도 안 나오면** 성공

#### 임시 파드 만들기 (작업 서버)

**여기서부터는 전부 AWS 작업 서버에서 한다.** Cloud Shell 에서 하면 `NotFound` 가 난다 (GCP 서버는 1단계에서 지웠다).
```bash
kubectl -n default run dr-reset --restart=Never --image=postgres:16-alpine --command -- sleep 3600
kubectl -n default wait --for=condition=Ready pod/dr-reset --timeout=120s
# 필요한 SQL 파일 3개를 파드 안으로 받는다 (작업 서버에 저장소가 없어도 된다)
kubectl -n default exec dr-reset -- sh -c 'cd /tmp && for f in cdc/subscription.sql scripts/dr/promote-prep.sql scripts/dr/verify-consistency.sql; do wget -q -O "$(basename $f)" "https://raw.githubusercontent.com/JWDJM/point-infra/main/$f"; done; ls -l /tmp/*.sql'
```
마지막 줄에 파일 3개가 보이면 된다. 파드는 1시간 뒤 스스로 멈춘다 — 그러면 `kubectl -n default delete pod dr-reset` 후 위 3줄을 다시 한다.

#### 2단계 — AWS DB 의 책갈피(슬롯) 삭제

```bash
kubectl -n default exec -it dr-reset -- psql "host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require" -W
```
`Password:` 가 나오면 `dr_replicator` 비밀번호를 붙여 넣는다 (화면에 안 보이는 게 정상). `point=>` 가 나오면 접속된 것이다. 한 줄씩 넣는다:
```sql
SELECT slot_name, active FROM pg_replication_slots;
```
→ `dr_subscription | f` 가 보여야 한다. **`t` 면 멈추고** 확인자에게 알린다 (아직 누가 쓰고 있다는 뜻).
```sql
SELECT pg_drop_replication_slot('dr_subscription');
SELECT count(*) FROM pg_replication_slots;
```
→ `0` 이면 성공. `\q` 로 나온다.

#### 3단계 — GCP DB: 앱 계정 잠금 + 표 비우기

```bash
kubectl -n default exec -it dr-reset -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W
```
`postgres` 비밀번호를 넣는다. **이제부터는 꼭 한 줄씩 붙여 넣고, 결과를 본 뒤 다음 줄로 간다.**

```sql
SELECT count(*) FROM pg_subscription;
```
→ `0` 이어야 한다 (훈련 때 구독을 이미 끊었다). **0 이 아니면 멈춘다.**
```sql
ALTER ROLE user_service NOLOGIN; ALTER ROLE point_command NOLOGIN; ALTER ROLE point_query NOLOGIN;
```
→ `ALTER ROLE` 이 3번 나오면 된다 (서비스 3개의 로그인을 막았다).
```sql
TRUNCATE users.app_user, users.user_credential, users.refresh_token, asset.linked_account, point.point_wallet, point.point_ledger, point.refund_request, public.dr_heartbeat;
```
→ `TRUNCATE TABLE` 이 나오면 된다. **GCP DB 만** 비우는 것이다 (AWS DB 는 건드리지 않는다).
- `users.refresh_token`(로그인 유지용 토큰)은 복제하는 표가 아니지만, 회원 표(`app_user`)를 가리키고 있어서 같이 비워야 한다. 빼면 `cannot truncate a table referenced in a foreign key constraint` 오류가 난다. GCP 쪽 토큰은 훈련 중에 생긴 것뿐이라 버려도 된다
- 위와 다른 표 이름이 오류에 나오면(새 표가 생긴 경우) **`CASCADE` 를 붙이지 말고** 멈춘다. `CASCADE` 는 연결된 표를 알아서 다 지우는데, 무엇이 지워질지 미리 알 수 없다. 확인자와 아래 명령으로 연결된 표를 찾아 목록에 넣는다:
  ```sql
  SELECT conrelid::regclass AS 가리키는_표, confrelid::regclass AS 가리킴받는_표 FROM pg_constraint WHERE contype='f' AND confrelid::regclass::text IN ('users.app_user','users.user_credential','asset.linked_account','point.point_wallet','point.point_ledger','point.refund_request','public.dr_heartbeat');
  ```

#### 4단계 — GCP DB: 구독 다시 걸기

같은 접속에서 이어서 한다. 구독을 걸려면 GCP DB 가 AWS DB 에 접속할 비밀번호(`dr_replicator`)가 필요하다. 명령줄에 직접 쓰지 않고 **입력 칸으로** 받는다.

> ⚠️ **`\prompt` 는 입력한 글자를 화면에 그대로 보여 준다** (`-W` 의 `Password:` 와 다르다). 2026-12-13 리셋에서 이 화면을 그대로 복사해 공유하는 바람에 비밀번호가 노출돼 교체해야 했다 (#279). 그래서 입력 전후로 화면 표시를 끄고 켠다:
```sql
\! stty -echo
```
```sql
\prompt 'dr_replicator 비밀번호: ' pw
```
→ `dr_replicator 비밀번호:` 가 나오면 **비밀번호만** 붙여 넣고 Enter (화면에 안 보이는 게 정상). ⚠️ 이 줄을 다음 줄과 같이 붙여 넣으면 다음 줄이 비밀번호로 들어가 버린다.
```sql
\! stty echo
```
→ 화면 표시를 다시 켠다. 이후 입력이 안 보이면 이 줄을 한 번 더 넣는다.
- `stty` 가 동작하지 않아 비밀번호가 화면에 보였다면: **그 화면을 복사·공유하지 않는다.** 결과를 공유할 때는 비밀번호 줄을 지우고 붙인다. 이미 공유했다면 `dr_replicator` 비밀번호를 교체한다 (등급 ③)
```sql
\set rds_conninfo 'host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require password=' :pw
```
```sql
\i /tmp/subscription.sql
```
→ `CREATE SUBSCRIPTION` 이 나오면 성공. 이 순간 AWS DB 에 새 책갈피가 생기고, 초기 복사(통째로 베끼기)가 시작된다. **오류가 나면 멈춘다.**
```sql
\unset pw
\unset rds_conninfo
```
→ 입력한 비밀번호를 메모리에서 지운다.
```sql
\i /tmp/promote-prep.sql
```
→ 다음 장애 때 자동 승격이 쓸 권한을 다시 준다. 오류 없이 끝나면 된다 (여러 번 해도 안전하다).

#### 5단계 — 잘 따라오는지 확인 (1~2분 뒤)

```sql
SELECT srrelid::regclass, srsubstate FROM pg_subscription_rel;
```
→ 7줄 모두 `r` (= 다 베꼈고 실시간으로 따라오는 중). `d` 는 아직 베끼는 중 → 1분 뒤 다시.
```sql
SELECT now() - ts AS lag FROM public.dr_heartbeat;
```
→ `00:00:01` 안팎 (= GCP 복사본이 1초 정도 늦게 따라온다). 몇 분 이상이면 멈추고 확인자에게 알린다.
```sql
SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ('user_service','point_command','point_query');
```
→ 3줄 모두 `f` (= 서비스 로그인이 막혀 있다). `\q` 로 나온다.

#### 6단계 — 양쪽 데이터가 같은지 확인

`<재구독 시각>` 에는 4단계를 한 시각을 `2026-12-13 19:00:00` 처럼 넣는다. 결과는 **파드 안 파일**(`-o`)로 저장한다 — 출력을 `>` 로 작업 서버 파일에 보내면 `Password:` 안내까지 파일로 들어가 화면이 멈춘 것처럼 보인다 (2026-12-13 실측).
```bash
kubectl -n default exec -it dr-reset -- psql "host=<GCP DB 주소> port=5432 dbname=point user=postgres sslmode=require" -W \
  -v since='<재구독 시각>+09' -f /tmp/verify-consistency.sql -o /tmp/verify-cloudsql.txt
kubectl -n default exec -it dr-reset -- psql "host=<AWS DB 주소> port=5432 dbname=point user=dr_replicator sslmode=require" -W \
  -v since='<재구독 시각>+09' -f /tmp/verify-consistency.sql -o /tmp/verify-rds.txt
kubectl -n default exec dr-reset -- diff /tmp/verify-rds.txt /tmp/verify-cloudsql.txt
```
→ 화면에는 `== [0] …` ~ `== [6] …` 제목만 나온다 (결과는 파일에).
→ `diff` 결과에서 다른 곳이 **[0] 실행 시각**과 **[6] heartbeat 시각** 두 군데뿐이면 성공 (두 명령을 실행한 시각이 달라서 생기는 차이). **[1] 표별 건수·[2] 지문(내용을 숫자 하나로 요약한 값)·[5] drift(지갑 잔액과 원장 합계의 차이, 0 이어야 한다)** 가 같아야 한다. 마지막 `exit code 1` 은 diff 가 "차이 있음" 을 알리는 값이라 오류가 아니다.

결과 파일에는 회원 번호 등이 들어 있다 → **이슈에는 건수와 "같음/다름" 만 쓰고**, 파일은 올리지 않는다.

#### 7단계 — 정리·기록

```bash
kubectl -n default delete pod dr-reset
```
DR 기록 이슈에 댓글: 각 단계를 한 시각(KST), 결과(슬롯 0, 7개 `r`, 지연, 6단계 판정), 버린 데이터 건수.

## 6. GCP Secret Manager 등록 (평시 준비, #122)

DR 앱이 쓸 시크릿을 **AWS 와 같은 값으로** GCP Secret Manager 에 미리 넣어 둔다. Failover 때는 AWS 에 접근하지 못할 수 있으므로(ADR-0010) 장애가 난 뒤가 아니라 평시에 한다.

| 언제 | 처음 1회 + JWT 키 교체·DB 비밀번호 변경 때마다 (AWS 를 바꾸면 GCP 도 같은 날 바꾼다). 월 1회 §0 점검에서 해시 비교 |
|---|---|
| 누가 | AWS·GCP 둘 다 로그인된 로컬 터미널의 운영자 (값이 화면·파일·셸 기록에 남지 않게 파이프로만 옮긴다) |
| 이름 | `point-dr-<서비스>` — Secret Manager ID 에는 `/` 를 쓸 수 없다. 대상: `db-migration`, `user-service`, `point-command`, `point-query` (event-service 는 DR 대상이 아님, ADR-0004). **칸(이름)은 Terraform** `envs/gcp-dr-standby/app-secrets.tf` 이 만들고 ESO 읽기 권한도 그 칸에만 준다 (#142) — 여기서는 값만 넣는다. #122 의 이전 절차(gcloud 로 칸 생성)를 실행한 적이 있으면, apply 전에 `terraform import 'google_secret_manager_secret.app["<서비스>"]' projects/<프로젝트 ID>/secrets/point-dr-<서비스>` 로 가져온다 (값·버전 유지) |
| 값 | AWS `point-prod/<서비스>` 와 같은 JSON 키 (`k8s/platform/external-secrets/README.md` 표). 다른 것은 두 가지뿐 |

- **`DB_URL`**: Cloud SQL Private IP 로 바꾼다 — `jdbc:postgresql://<Cloud SQL Private IP>:5432/point?sslmode=require` (SSL 설정은 `modules/gcp/cloudsql` 구현 때 맞춘다)
- **`REDIS_HOST`·`REDIS_PORT`**: 넣지 않는다 — DR 에는 Redis 가 없고 point-command 는 `REWARD_STREAM_ENABLED=false` (ADR-0004·0019)
- **같은 값이어야 하는 것**: `JWT_PRIVATE_KEY`·`JWT_PUBLIC_KEY`(같은 키 쌍 — Failover 후에도 기존 토큰이 유효), `DB_USERNAME`·`DB_PASSWORD`(Cloud SQL 계정은 `scripts/db/app-roles.sql` 을 같은 비밀번호와 `-v migrator_login=LOGIN -v app_login=NOLOGIN` 으로 만든다 — 앱 계정은 승격 때 LOGIN, `point_migrator` 는 평시에도 LOGIN, ADR-0025)

```bash
# 값은 변수·파일에 담지 않고 AWS → GCP 로 바로 넘긴다. <...> 는 실행할 때 채운다 (커밋·이슈에 쓰지 않는다)
# 한 서비스라도 실패하면 거기서 멈춘다 (pipefail) → 원인을 고친 뒤 실패한 서비스부터 다시 실행한다
(
  set -euo pipefail
  CLOUDSQL_URL='jdbc:postgresql://<Cloud SQL Private IP>:5432/point?sslmode=require'
  for svc in db-migration user-service point-command point-query; do
    # 칸은 Terraform 이 만든다 — 없으면 gcp-dr-standby apply 가 안 된 것 (gcloud 로 만들면 ESO 읽기 권한이 없다)
    gcloud secrets describe "point-dr-$svc" >/dev/null || { echo "칸 없음: point-dr-$svc — gcp-dr-standby apply 먼저"; exit 1; }
    aws secretsmanager get-secret-value --secret-id "point-prod/$svc" --query SecretString --output text \
      | jq -ec --arg url "$CLOUDSQL_URL" '.DB_URL = $url | del(.REDIS_HOST, .REDIS_PORT)' \
      | gcloud secrets versions add "point-dr-$svc" --data-file=- \
      || { echo "실패: $svc — 여기서 멈춤"; exit 1; }
    echo "등록: $svc"
  done
)
```

확인은 평문이 아니라 해시로 한다 (같은 키 쌍·같은 비밀번호인지):

```bash
# 서비스별로 있어야 하는 키만 비교한다. 조회 실패나 값이 비어 있으면 "같음"이 아니라 "확인 실패"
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

- 이전 버전은 확인 후 `gcloud secrets versions disable` 로 끈다 (ESO 는 `latest` 를 읽는다)
- 클러스터에서 읽는 쪽: ClusterSecretStore `gcp-sm`(auth·projectID 없음 — ESO 컨트롤러 KSA 의 Workload Identity) + `overlays/gcp-dr/external-secrets.yaml` (#142). Failover 8단계에서 Secret 이 안 생기면 `kubectl -n point get externalsecret` 의 상태(권한·칸 이름)부터 본다

## 부록 A. 설계 근거 — Failover 순서는 왜 이렇게 되어 있나

- **왜 이 순서인가:** Cloud SQL 은 Private IP(`10.30.0.0/20`) 전용이라 GitHub-hosted runner 에서는 `psql` 로 접속할 수 없다. runner 는 GCP API(gcloud, Terraform)만 쓰고, SQL 이 필요한 6·7단계는 GKE 생성 직후 클러스터 내부(같은 VPC)의 일회성 Pod/Job 으로 실행한다. Gateway·maintenance 는 5단계 직후 바로 뜨고(LB 생성 시작), `db-migration` Job 은 7단계(앱 계정 LOGIN) 전까지 접속 실패로 재시도한다(Job backoff + ArgoCD sync retry). 승격 후 Job 이 성공하면 user-service·point-command·point-query(wave 1)가 배포된다 (ADR-0024).
- **RPO 기록 주의:** 장애 후 `now() - ts` 는 "장애 발생 후 경과 시간" 이지 RPO 가 아니다. 복제 지연(`replication_lag`)은 평시·드릴 지표로만 쓰고, 실제 RPO = (Main 중단 시각, AWS 기록으로 사후 확정) − `last_replicated_at`.
- **구독 해제를 승격 전에 끝내야 하는 이유:** 구독이 남은 채 승격하면 AWS 가 복구되는 순간 구독이 다시 붙어, 승격된 Cloud SQL 에 AWS 변경이 섞인다. 실제 장애에는 EKS·VPN 이 죽어 평시 경로(EKS 임시 파드)를 못 쓰므로 해제는 DR 쪽 GKE 에서 한다 (ADR-0010). 그래서 승격 Job 이 구독이 없어질 때까지 기다린다.
- **구독 해제 순서:** AWS 가 응답하지 않을 때 바로 `DROP SUBSCRIPTION` 하면 RDS 의 slot 을 지우려다 멈춘다. 드릴(클론)에서는 반대로 RDS 가 살아 있어 **원본 구독이 쓰는 slot 을 지워 평시 복제가 끊긴다.** 그래서 항상 `slot_name = NONE` 으로 연결을 먼저 끊는다 (ADR-0020).
- **지갑 잔액 보정:** 논리 복제는 트랜잭션 단위로 적용하므로 원장과 지갑이 어긋나지 않는 것이 정상이다. `reconcile-wallet.sql` 은 안전장치로 유지하고, drift 가 나오면 불일치 내역을 Failback 대사 자료로 남긴다 (드릴에서 drift 0 이 반복 확인되면 재검토).
