# DR Runbook — Failover / Failback

> 원칙: **승인 1회 이후 사람이 콘솔에서 하는 작업은 0개.** 모든 단계는 `.github/workflows/dr-failover.yml` 이 수행하고, 이 문서는 각 단계의 의미와 실패 시 수동 대응을 기록한다.

## 0. 전제 조건 (평시 점검 — 월 1회)
- [ ] 복제 Lag p99 ≤ 5초, RDS slot `dr_subscription` 활성·`OldestReplicationSlotLag` 정상
- [ ] Artifact Registry에 최신 db-migration·user-service·point-command·point-query 이미지 존재 (ECR과 태그 일치)
- [ ] GCP Secret Manager 시크릿 최신화 (§6 — JWT 키·DB 비밀번호가 AWS 와 같은 값인지 해시 비교)
- [ ] Cloud SQL 에 `scripts/dr/promote-prep.sql` 적용 — `point_migrator` 에 앱 계정 LOGIN 전환 권한(CREATEROLE·app role ADMIN) 부여 (상시 superuser 불필요, 설계 C, point-infra#279). 구독 해제 권한은 Cloud SQL 이 막아(42501, 2026-12-10 실측) **폴백**: 승격 때 구독 해제만 운영자가 cloudsqlsuperuser 로 수동 — `scripts/dr/teardown-subscription.sh` (GKE 임시 파드, 장애 중에도 AWS 경로 불필요). 구독을 다시 만든 뒤(Failback 7단계)마다 재적용
- [ ] `gcp-dr-compute` plan 성공 (GCS state 접근 확인)
- [ ] Route 53 Secondary 레코드 = GCP Static IP
- [ ] 온콜·승인자 연락망 최신
- [ ] 로그 이관 준비 (#448) — GitHub environment `dr-archive-export`(배포 브랜치 main, 승인자), Variable `GCP_DR_ARCHIVE_SA`, Secret `AWS_DR_ARCHIVE_ROLE_ARN` 등록. GCS `point-platform-dr-obs-archive` 에 Cloud SQL 로그 파일이 쌓이는지

## 1. 장애 선언 기준

> 원칙: DR 가동은 **사람의 감이 아니라 아래 신호와 조건**으로 정한다. 조건이 충족되면 선언하고, 충족되지 않으면 선언하지 않는다.
> ⚠️ 표에서 "구축 전"인 신호는 #303 에서 만든다. 그 전까지는 해당 칸을 콘솔에서 직접 확인한다.

### 1-1. 역할

| 역할 | 하는 일 |
|---|---|
| **IC** (Incident Commander, 장애 대응 총괄) | 신호 확인, 장애 위치 판별, DR 선언, 단계 진행 지휘, 중단 판단. **직접 조치하지 않는다** |
| 승인자 | `dr-production` 환경 승인 (ADR-0011). IC 와 다른 사람 |
| 기록자 | 시각·신호 값·결정을 장애 채널에 기록 (1-5 양식) |

### 1-2. 판정 신호

AWS 장애 중에는 AWS 경로 알림이 늦거나 오지 않을 수 있다 → **GCP 경로 알림을 기준으로 판단한다.** AWS 장애 공지는 늦게 올라오는 경우가 많으므로, 공지가 없다고 판정을 미루지 않는다.

| 신호 | 경로 | 실패 조건 | 뜻 | 상태 |
|---|---|---|---|---|
| 외부 접속 확인 (Uptime Check) | GCP | 2개 이상 지역에서 3분 연속 실패 | 바깥에서 서비스에 접속이 안 된다 | 구축 전 |
| Route 53 상태 확인 (ALB 직접) | AWS | 3분 연속 Unhealthy | AWS 로드밸런서·앱이 응답하지 않는다 | 구축 전 |
| ALB 오류율 · 정상 대상 수 | AWS | 5xx 50% 초과 또는 정상 대상 0, 3분 | 앱이 오류를 내거나 모두 내려갔다 | 구축 전 |
| 헬스체크 DB 항목 | 위 두 확인의 응답 내용 | DB 항목만 DOWN | 앱은 살아 있고 DB 연결이 안 된다 | - |
| 복제 신호 (Cloud SQL 쓰기량) | GCP | 2분 이상 쓰기 0 | AWS → GCP 복제가 멈췄다 | 구축 전 |
| VPN 터널 | GCP | 4개 모두 Down | 두 클라우드 사이 네트워크가 끊겼다 | 구축 전 |
| AWS Health 이벤트 (서울: EC2·EKS·ELB·RDS·ElastiCache) | AWS | 이벤트 발생 | AWS 가 장애를 공식 인정했다 | 구축 전 |

### 1-3. 장애 위치 판별 (✕ 실패, ○ 정상, - 무관)

| 판정 | 외부 접속 | Route 53 | ALB 오류 | DB 항목 | 복제 신호 | VPN | 할 일 |
|---|---|---|---|---|---|---|---|
| **AWS 리전 장애** | ✕ | ✕ | ✕ 또는 지표 없음 | - | ✕ | ✕ | **1-4 조건 판정** |
| 앱 장애 | ✕ | ✕ | ✕ | - | ○ | ○ | 최근 배포 확인 → ArgoCD 롤백 |
| RDS 장애 | ✕ | ✕ | ✕ | ✕ | ✕ | ○ | RDS Multi-AZ 장애조치 완료 대기·확인 |
| 도메인(DNS) 문제 | ✕ | ○ | ○ | ○ | ○ | ○ | DNS 레코드·설정 확인 |
| 복제 경로만 정지 | ○ | ○ | ○ | ○ | ✕ | ✕ 또는 ○ | P1: VPN·구독 복구. **DR 가동 안 함** |
| 감시 쪽 문제 | 1개 지역만 ✕ | ○ | ○ | ○ | ○ | ○ | 관찰 계속 |

### 1-4. 가동 조건 — 아래 **모두** 충족 시 선언

1. 외부 접속 확인(2개 이상 지역)과 Route 53 상태 확인이 **둘 다** 실패한다.
2. 1-3 판정이 **AWS 리전 장애**다.
3. 첫 실패 시각(**T0**)부터 **15분** 동안 1번 상태가 계속된다. 중간에 회복되면 T0 를 다시 잡는다.
4. 아래 제외 상황에 해당하지 않는다.

| 제외 상황 | 대신 할 일 |
|---|---|
| **직전 변경**: T0 전 30분 안에 배포·인프라 변경이 있었다 (ArgoCD 동기화 이력, Terraform apply 이력) | 먼저 롤백. 롤백 후 10분 안에 회복되지 않으면 제외를 풀고 3번을 다시 판정 |
| **외부 접속만 실패**: Route 53 상태 확인은 정상 | 1-3 의 도메인(DNS) 문제 또는 감시 쪽 문제로 처리 |
| **데이터 오류**: 잘못된 삭제·수정 | RDS 시점 복구(PITR). DR 로 해결되지 않는다 (오류도 그대로 복제됨) |

- **단축:** AWS Health 이벤트가 있으면 3번의 15분을 **5분**으로 줄인다.
- **예외 결정:** 조건과 다르게 결정하려면 IC 와 승인자가 함께 동의하고, 사유를 1-5 기록에 남긴다.

### 1-5. 선언 기록 (기록자, 장애 채널에 게시)

```
[DR 선언] 시각 HH:MM KST  IC ___  승인자 ___
T0 HH:MM KST (경과 __분)
외부 접속 실패 지역 __/__, Route 53 Unhealthy (HH:MM~)
판정: AWS 리전 장애 — 복제 신호 __, VPN __, ALB 오류 __
직전 30분 변경: 없음 (ArgoCD/Terraform 이력 확인)
AWS 장애 공지: 있음 / 없음
모드: 실전 / 훈련
```
이 기록의 첫 줄을 `dr-failover.yml` 실행 시 `reason` 입력에 그대로 쓴다.

## 2. Failover 절차

| # | 단계 | 실행 | 검증 | 실패 시 |
|---|---|---|---|---|
| 1 | 워크플로 실행 | `dr-failover.yml` (workflow_dispatch, reason 입력) | 승인 요청 도착 | - |
| 2 | 승인 | `dr-production` 환경 Reviewer | 승인 기록 | - |
| 3 | Cloud SQL 준비 | runner: `promote-cloudsql.sh prepare` (gcloud API — 드릴이면 클론 생성) | 인스턴스 RUNNABLE | `gcloud sql` 수동 실행 |
| 4 | 컴퓨팅 생성 | `terraform apply envs/gcp-dr-compute` | GKE RUNNING | 재시도 1회 → 존(zone) 변경 변수 |
| 5 | GitOps 부트스트랩 | Terraform helm_release (ArgoCD + root-gcp-dr + apps-gcp-dr — AR 주소 주입, #122) — `envs/gcp-dr-compute` 의 `module "argocd"` 가 `module "gke"` 다음에 실행된다 (#247) | ArgoCD Apps Healthy | Terraform 재실행. apps-gcp-dr 는 Git 에 없어서(프로젝트 ID 주입) `kubectl apply -k` 로 대신할 수 없다 |
| 6 | 복제 종료 확인 · RPO 근거 기록 | 클러스터 내부 Pod: `record-rpo.sh` → `last_replicated_at`(heartbeat `ts`), `last_ledger_at`(`max(point_ledger.created_at)`) | 값 기록 | 기록만 하고 진행 |
| 7 | Cloud SQL 승격 | 클러스터 내부 Job: `promote-cloudsql.sh promote` → 구독 해제 시도(migrator 는 42501 로 실패 = 예상) → **구독 해제 게이트**: `dr_subscription` 이 남아 있으면 최대 20분(`DR_SUB_WAIT`) 대기 — 그 사이 운영자가 `scripts/dr/teardown-subscription.sh` 실행(GKE 임시 파드, cloudsqlsuperuser, AGENTS §4.1 ③) → 앱 계정 LOGIN(`user_service`·`point_command`·`point_query`), `fix-sequences.sql`, `reconcile-wallet.sql` | 게이트 통과(구독 0), 앱 계정 접속 성공, drift 건수 기록 | 같은 SQL 을 `kubectl run` 으로 수동 실행 |
| 8 | 앱 기동 | ArgoCD 자동 동기화 — wave -1: ExternalSecret(Secret Manager → Secret, Ready 여야 다음 wave. ESO 가 늦게 뜨면 여기서 실패 → retry, #166), wave 0: maintenance·Gateway + `db-migration` Job (승격 후 성공), wave 1: user-service·point-command·point-query, wave 2: HTTPRoute(경로 전환) | Job Complete, readiness OK | `kubectl -n point logs job/db-migration`, 이미지 태그/시크릿 확인 |
| 9 | 트래픽 전환 | `scripts/dr/switch-dns.sh to-gcp` | `dig` 결과 GCP IP | §4 DNS 전환 시나리오 |
| 10 | 스모크 테스트 | `smoke-test.sh` (`DR_BASE_URL` = GitHub Variables) — 로그인 → 잔액 조회 → 내역 조회 | 200 OK | 롤백 판단 |
| 11 | 공지 | 이벤트 점검 공지, 상태 페이지. **"이벤트 보상은 서비스 정상화 후 지급"** (미반영 당첨은 Failback 6단계에서 반영, ADR-0018) | - | - |

> **왜 이 순서인가:** Cloud SQL 은 Private IP(`10.30.0.0/20`) 전용이라 GitHub-hosted runner 에서는 `psql` 로 접속할 수 없다. runner 는 GCP API(gcloud, Terraform)만 쓰고, SQL 이 필요한 6·7단계는 GKE 생성 직후 클러스터 내부(같은 VPC)의 일회성 Pod/Job 으로 실행한다. Gateway·maintenance 는 5단계 직후 바로 뜨고(LB 생성 시작), `db-migration` Job 은 7단계(앱 계정 LOGIN) 전까지 접속 실패로 재시도한다(Job backoff + ArgoCD sync retry). 승격 후 Job 이 성공하면 user-service·point-command·point-query(wave 1)가 배포된다 (ADR-0024).
>
> **RPO 기록 주의:** 장애 후 `now() - ts` 는 "장애 발생 후 경과 시간" 이지 RPO 가 아니다. 복제 지연(`replication_lag`)은 평시·드릴 지표로만 쓰고, 실제 RPO = (Main 중단 시각, AWS 기록으로 사후 확정) − `last_replicated_at`.
>
> **구독 해제를 승격 전에 끝내야 하는 이유:** 구독이 남은 채 승격하면 AWS 가 복구되는 순간 구독이 다시 붙어, 승격된 Cloud SQL 에 AWS 변경이 섞인다. 실제 장애에는 EKS·VPN 이 죽어 평시 경로(EKS 임시 파드)를 못 쓰므로 해제는 DR 쪽 GKE 에서 한다 (ADR-0010). 그래서 승격 Job 이 구독이 없어질 때까지 기다린다.
>
> **구독 해제 순서:** AWS 가 응답하지 않을 때 바로 `DROP SUBSCRIPTION` 하면 RDS 의 slot 을 지우려다 멈춘다. 드릴(클론)에서는 반대로 RDS 가 살아 있어 **원본 구독이 쓰는 slot 을 지워 평시 복제가 끊긴다.** 그래서 항상 `slot_name = NONE` 으로 연결을 먼저 끊는다 (ADR-0020).
>
> **지갑 잔액 보정:** 논리 복제는 트랜잭션 단위로 적용하므로 원장과 지갑이 어긋나지 않는 것이 정상이다. `reconcile-wallet.sql` 은 안전장치로 유지하고, drift 가 나오면 불일치 내역을 Failback 대사 자료로 남긴다 (드릴에서 drift 0 이 반복 확인되면 재검토).

**완료 시 기록:** 승인 시각, 각 단계 소요 시간, 최종 RTO, 실제 RPO → `dr-drill-plan.md` 결과 표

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
| 7 | 정방향 복제 재구성 | 역방향 구독(RDS)·발행(Cloud SQL) 제거 → Cloud SQL 대상 테이블을 비운 뒤 `cdc/subscription.sql` 로 재구독 (초기 복사, RDS 에 slot 재생성) |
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
