# 테스트 전략

## 1. 테스트 피라미드

| 레벨 | 도구 | 대상 | 실행 | 상태 |
|---|---|---|---|---|
| Unit | JUnit 5 | 도메인 로직 (원장 계산, 판정) | PR | ✅ |
| Architecture | ArchUnit | 모놀리스 모듈 경계 | PR | ✅ `ModuleBoundaryTest` |
| Integration | Testcontainers (PostgreSQL, Redis) | 멱등 소비(Stream PEL 재시도·DLQ 포함), Lua 스크립트(판정 + `XADD` 원자성) | PR | ✅ 인증 흐름·JWT, 멱등 동시성, consumer, 출석·퀴즈 동시성 |
| IaC | tflint, checkov, terraform validate | Terraform | PR | 🟡 정적 검증만 (원격 plan 비활성) |
| Load | k6 | 이벤트 폭주 | 수동 / 릴리스 전 | 🟡 아래 |
| Chaos | AWS FIS, kubectl (노드/파드 종료) | 복원력 | 월 1회 | ❌ |
| DR | dr-failover 워크플로 | RTO/RPO | [dr-drill-plan](../06-disaster-recovery/dr-drill-plan.md) | ❌ 훈련 기록 없음 |

## 2. 부하 테스트 시나리오 (k6)

| 시나리오 | 패턴 | 목표 | 검증 포인트 |
|---|---|---|---|
| S1 Baseline | user-service·point-query 100 RPS 30분 (잔액 조회 위주) | p95 < 300ms | 평시 기준선 |
| S2 Spike | event 0 → 20,000 RPS (10초 내) 5분 유지 | p95 < 500ms, 에러 < 0.1% | KEDA 사전 확장 有/無 비교 |
| S3 Duplicate | 동일 사용자 동시 10회 제출 | 지급 1회 | Redis 원자성 + 원장 멱등 |
| S4 Stock | 당첨 5,000명, 참여 50,000명 | 정확히 5,000건 지급 | 초과 지급 0 |
| S5 Isolation | S2 실행 중 point-query·user-service 지연 측정 | p95 변화 < 10% | 장애/부하 격리 |
| S6 Spot 회수 | S2 중 Spot 노드 강제 종료 | 에러율 < 1% | PDB, 재스케줄 |

- 스크립트: `load-test/k6/s2-event-spike.js`, `s3-duplicate.js` 만 있다 (S1, S4~S6 없음).
- ⚠️ `s2-event-spike.js` 는 아직 5,000 RPS 이고 정답 제출만 보낸다. S2 목표(20,000 RPS)와, 조회 요청이 대부분인 [NFR-01 산정 가정](../00-overview/requirements.md#2-비기능-요구사항)에 맞춘 변경이 남아 있다.
- ⚠️ 두 스크립트 모두 **`X-User-Id` 헤더로 사용자를 지정**한다. 이 방식은 point-backend 에서 제거됐다(JWT 전환) → 그대로 돌리면 전부 401. 로그인으로 받은 access token 을 `Authorization: Bearer` 로 보내도록 바꾸고, 사용자 분포가 필요하면 토큰 풀(가입 API 로 계정 N개)을 만든다. access token 수명 15분에 주의.

### 비교 실험 (포트폴리오 핵심 그래프)
| 실험 | A | B | 측정 |
|---|---|---|---|
| 사전 확장 효과 | HPA만 | KEDA Cron + HPA | 첫 30초 에러율·지연 |
| 노드 확장 속도 | Cluster Autoscaler | Karpenter | Pending → Running 시간 |
| 격리 효과 | 전체 모놀리스 (event 포함) | 서비스 분리 (ADR-0024) | point-query·user-service p95 |

## 3. 결과 기록 위치
`load-test/results/YYYYMMDD-<scenario>.md` + Grafana 스냅샷
