# ADR-0031: Failback 데이터 단계를 승인 4번짜리 워크플로로 자동화하고, 보상 consumer 는 DR 깃발을 보고 스스로 멈춘다
- 상태: Accepted · 날짜: 2026-12-14 KST (Accepted 2026-12-15 — 전체 훈련 검증, #279)
- 관련: ADR-0011 (승인 기반 DR 실행), ADR-0016·0030 (DR 깃발 = GCS `dr-flag`), ADR-0019 (보상 Redis Stream consumer), ADR-0020 (역방향 복제 Failback), ADR-0010 (DR 경로 AWS 비의존)
- 논의: point-infra#543, point-backend#82 (2026-12-14 Failback 녹화 회고 후 팀 합의)

## 맥락
- 2026-12-14 Failback 은 runbook §5-1 의 명령을 사람이 작업 서버에서 복사·붙여넣기로 실행했다. 약 40분이 걸렸고, 비밀번호를 단계마다 다시 입력하거나, root·ssm-user 권한 차이, 자리표시자(`<…>`) 오입력, 로컬에 `dig` 이 없는 문제로 여러 번 멈췄다.
- 11단계(보상 consumer 재개)는 매번 "정지 PR → Failback 중 Revert" 를 해야 해서, 같은 내용의 PR 이 Failback 마다 2개씩 생겼다(#524·#539·#541·#542).
- 목표: **처음 온 팀원도** 문서를 보고 그대로 할 수 있는 수준. 사람이 하는 일은 판단(승인)만 남긴다.

## 결정
### 1. `dr-failback.yml` = 실행 1번 + 승인 4번
| job | 단계 (runbook §5-1) | 승인 전 사람이 확인할 것 |
|---|---|---|
| ① 점검 | 1 AWS 무변경 plan · 2 사전 점검 · 3 RDS 단독 데이터 0건 · 4 Cloud SQL 역방향 발행 | 점검 공지·팀 합의 |
| ② 복귀 | 5·6 역방향 구독·초기 복사 → 7 쓰기 중단 → 8 최종 비교 → 9 정리 → 10 DNS AWS → AWS 스모크(작업 서버, #553) (멈추지 않음) | ① 의 ✅, 사용자 공지 |
| ③ 복제 재구성 | 12 정방향 복제 | 브라우저 확인 (로그인·잔액·내역·사용 1건) |
| ④ 정리 | 13 임시 파드 삭제 + `gcp-dr-compute` destroy | ③ 의 ✅ |

- 각 job 은 `environment: dr-production` (main 한정 + 승인자) 이다. 판정은 스크립트가 한다 — 모든 단계가 `✅ PASS` 또는 `❌ FAIL` 한 줄로 끝나고, FAIL 이면 그 자리에서 멈춘다.
- ② 는 한 번 끝난 단계를 다시 실행하지 않는다(완료 표시 파일). job 을 다시 실행(re-run)하면 실패한 단계부터 이어진다.
- 비상용 `mode=reopen-gcp-writes`: 7단계(쓰기 중단) 뒤 실패로 멈출 때 Cloud SQL 앱 계정 로그인을 되살려 GCP 서비스를 계속한다.

### 2. DB 단계는 AWS 공용 작업 서버에서, 같은 커밋의 스크립트로
- RDS·Cloud SQL 은 둘 다 사설망이라 GitHub runner 에서 접속할 수 없다. 사설망 양쪽에 닿는 곳은 prod 작업 서버(EKS 안 임시 psql 파드)뿐이다 (2026-12-14 실측).
- 경로: runner → **SSM Run Command**(`AWS-RunShellScript`) → 작업 서버가 **워크플로와 같은 커밋**의 레포를 받아 `scripts/dr/failback/run.sh <stage>` 실행 → 임시 파드 `default/dr-failback` 에서 `steps/*.sh`.
- 새 역할 `gha-dr-failback`: 신뢰는 `environment:dr-production` 만. 권한은 Name 태그가 `point-prod-ops-terraform` 인 인스턴스에 `AWS-RunShellScript` 전송 + 결과 읽기 + `ec2:DescribeInstances` 뿐이다.
  - 서버 역할이 관리자라 "명령 전송 = 서버 권한" 이다. 그래서 신뢰를 승인이 필요한 environment 로만 열고, 보내는 명령은 워크플로 파일에 고정했다 (입력값을 명령에 넣지 않는다).

### 3. 비밀번호는 Secrets Manager 에서 서버가 직접 읽는다
| 계정 | 위치 |
|---|---|
| RDS 마스터 | RDS 관리형 secret (`describe-db-instances` 의 `MasterUserSecret` 로 찾는다) |
| RDS `dr_replicator` | `point-prod/dr-replicator` (기존) |
| Cloud SQL `postgres` | `point-prod/dr-cloudsql-admin` (**신규**, 값은 사람이 넣는다 — AGENTS §4.1 ③) |
| AWS 스모크 계정 | `point-prod/dr-smoke` (#553 — prod ALB 가 허용 IP 만 받아 스모크를 runner 대신 작업 서버에서 하므로 서버가 읽는다) |
- 값은 `kubectl exec` 의 stdin 으로만 파드 파일(`~/.pgpass` 등)에 넘긴다. 명령줄·환경 변수·로그에 남지 않는다. 역방향 복제 계정 비밀번호는 매번 새로 만들고 9단계에서 지운다.
- Failback 은 AWS 가 정상일 때 하는 작업이라 AWS Secrets Manager 를 써도 ADR-0010(장애 때 AWS 비의존)에 걸리지 않는다. Failover 경로는 바꾸지 않는다.

### 4. 보상 consumer 는 DR 깃발이 `aws` 일 때만 동작한다 (point-backend#82)
- point-command 가 `DR_FLAG_URL`(GCS 공개 객체)을 10초마다 읽는다. `aws` 가 아니면 즉시 멈추고, `aws` 로 돌아오면 스스로 재개한다. 읽기 실패는 3번 연속일 때 멈춘다 (기동 직후에는 첫 확인 전까지 멈춤).
- Failover `[9]` 에서 깃발이 `gcp` 가 되면 AWS consumer 가 멈추고, Failback 10단계에서 `aws` 로 바뀌면 재개된다 → **11단계·정지 PR 이 없어진다.**
- GCP(DR) 에서는 `REWARD_STREAM_ENABLED=false` 라 이 기능 자체가 만들어지지 않는다 → Failover 동작은 그대로다.
- prod 는 egress 를 막고 있어 길을 연다: point-command 파드만 사설 대역 밖 443 (NetworkPolicy `allow-dr-flag-egress`) + DNS Firewall 에 `storage.googleapis.com` 허용. GCS 는 고정 IP 대역이 없어 CIDR 로 더 좁힐 수 없다.

## 고려한 대안
| 대안 | 장점 | 단점 | 기각 이유 |
|---|---|---|---|
| runbook 명령 개선만 (사람이 복사·실행) | 변경 적음 | 녹화에서 본 실수(권한·자리표시자·비밀번호 반복)가 그대로 | 처음 온 팀원이 할 수 없다 |
| GKE 안 Job 으로 실행 (Failover 처럼) | 작업 서버 불필요 | GKE 에서 RDS 접속 경로·비밀번호 전달이 새로 필요, ④ 에서 GKE 를 지운다 | 실측된 경로(작업 서버)를 버릴 이유가 없다 |
| 보상 정지·재개를 PR 로 유지 | 앱 변경 없음 | Failback 마다 PR 2개, 순서 실수 위험 | 팀이 PR 을 줄이기로 합의 |
| consumer 가 AWS API(Route 53 헬스체크)를 본다 | GCS 불필요 | 앱 코드에서 클라우드 SDK 직접 호출 금지(AGENTS §5), 앱 파드에 IAM 권한 필요 | 규칙 위반 |

## 결과
- 긍정: 사람 입력은 실행 1번 + 승인 4번. 비밀번호 입력 0번. 11단계 PR 이 없다. 단계별 판정이 자동이다.
- 부정: `gha-dr-failback` 은 관리자 권한 서버에 명령을 보낼 수 있다 (environment 승인으로 통제). point-command 파드에 443 egress 가 생긴다. 깃발 주소를 3번 연속 못 읽으면 평시에도 보상 적립이 잠시 멈춘다 (지표 `reward_stream_paused`, 로그 `reward consumer PAUSED`).
- 순서 (중요): ① 이 PR 머지 + `global/aws/github-oidc`·`envs/aws-prod/10-network`·`envs/aws-prod/20-data` apply → ② `point-prod/dr-cloudsql-admin` 값 입력, GitHub Secret `AWS_DR_FAILBACK_ROLE_ARN` 등록 → ③ point-backend#82 머지·prod 이미지 반영. **③ 이 ① 보다 먼저면 prod 보상 consumer 가 깃발을 못 읽어 멈춘다.**
- 후속: `reward_stream_paused` 알림 규칙. FIS 뒤 작업 서버 SSM 명령 통로 미연결의 근본 원인 확인·자동 대응 (#279).

## 검증 (2026-12-15 전체 훈련, #279)
FIS 리전 장애 → Failover → Failback 을 2회 수행했다. 2회차 실측:

| 항목 | 실측 |
|---|---|
| ① 점검 / ② 복귀 / ③ 복제 재구성 / ④ 정리 | 1분 11초 / 2분 34초 / 32초 / 14분 8초 |
| 사용자 쓰기 중단 (7단계 → DNS 전환) | **1분 49초** |
| Failback 완료 (실행 → ③) | **5분 35초** (2026-12-14 수동 40분 이상) |
| 보상 consumer | 깃발 `aws` 전환 직후 `RESUMED (flag=aws)` — 11단계·정지 PR 없이 자동 재개 |

1회차에서 찾아 고친 것 (#553):
- AWS 스모크를 runner 에서 실행해 prod ALB(허용 IP 만)에 막혔다 → 스모크를 작업 서버에서 실행, 계정은 `point-prod/dr-smoke`. ② 뒤 실패 시 이어서 하는 `mode=resume-resubscribe` 추가.
- FIS 뒤 작업 서버의 SSM 명령 통로가 다시 붙지 않아 명령이 전달되지 않았다 (2회 모두 재현, 재부팅으로 복구) → 전달 상한 5분 후 "재부팅" 안내로 멈추고 뒤늦게 실행하지 않게 했다. 훈련 순서에 FIS 뒤 재부팅을 기본 단계로 넣었다.

승인 4번은 유지한다 — ③ 은 GCP 쪽 데이터를 비우는 되돌릴 수 없는 지점이라 그 앞에서 사람이 AWS 서비스를 브라우저로 확인한다. ④ 는 비용 정리라 실패해도 서비스·DR 준비 상태에 영향이 없다.
