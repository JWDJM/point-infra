# 하이브리드 아키텍처: 모듈러 모놀리스 + 선택적 MSA

> **ADR-0024 (Proposed, 제안 승인 — 구현 완료, DR 리허설 후 Accepted):** core-service 는 **user-service · point-command · point-query** 로 분리됐다. 1·2절은 ADR-0001 당시의 판단 근거로 남겨 두고, 3·4절은 현재 구조다.

## 1. 왜 전체 MSA가 아닌가

| 관점 | 전체 MSA | 모듈러 모놀리스 + 선택적 MSA |
|---|---|---|
| 네트워크 지연 | 서비스 간 호출마다 홉 추가 | 대부분 in-process 호출 |
| 분산 트랜잭션 | Saga/보상 트랜잭션 다수 필요 | 원장은 단일 DB 트랜잭션 |
| 운영 비용 | 서비스 수 × (배포, 모니터링, 온콜) | 서비스 2개 |
| 확장 효율 | 도메인별 독립 확장 | 폭주 도메인만 독립 확장 (실제 필요한 부분) |
| 팀 규모 적합성 | 다수 팀 | 소규모 팀 / 1인 |

**결론:** 트래픽 패턴이 이질적인 도메인(event)만 분리하면 MSA 이점의 대부분을 얻고 비용의 대부분을 피할 수 있다.

## 2. 분리 기준 (Decision Criteria)

어떤 도메인을 MSA로 뺄지 판단하는 기준:

| 기준 | 질문 | event | point | user |
|---|---|---|---|---|
| 트래픽 이질성 | 다른 도메인과 피크 패턴이 다른가? | ✅ | ❌ | ❌ |
| 확장 독립성 | 이 도메인만 크게 확장해야 하나? | ✅ | ❌ | ❌ |
| 장애 격리 | 이 도메인 장애가 전체로 번지면 안 되나? | ✅ | - | - |
| 데이터 결합도 | 다른 도메인과 트랜잭션을 공유하나? | 낮음 | 높음 | 중간 |
| DR 필요성 | 리전 장애 시 반드시 살아야 하나? | ❌ | ✅ | ✅ |

## 3. 서비스 경계 (ADR-0024)

```
user-service   (com.pointplatform.user)        회원·인증, JWT 발급·JWKS      DB: users 스키마 (user_service)
point-command  (com.pointplatform.pointcommand) 포인트 사용 + 보상 Stream 적립  DB: point 스키마 쓰기 (point_command, 원장은 INSERT 만)
point-query    (com.pointplatform.pointquery)   잔액·내역·원장 집계·/api/health DB: point 스키마 SELECT (point_query)
event-service  (com.pointplatform.event)        출석·퀴즈·대기열              Redis 만
libs/common    응답 형식·에러 코드 계약·@LoginUser·JWT 검증 (도메인 로직 없음)
db-migration   Flyway 실행 Job (서비스는 Flyway 를 실행하지 않음)
```

규칙:
- 서비스끼리 코드를 직접 참조하지 않는다 (공유는 `libs/common` 만). 서비스 간 동기 호출도 없다 — 사용자는 JWT `sub` 로 식별.
- 경계는 **배포 단위 + DB 권한**이 강제한다 (서비스 계정은 자기 스키마만, `db-migration` 의 `afterMigrate.sql`). point 스키마만 command·query 가 공유하는 의도된 예외 (스키마 변경은 point-command 소유, 하위 호환으로만).
- 서비스 안의 레이어 방향은 ArchUnit 으로 강제 (user-service `LayerRuleTest`).
- 미구현 asset·cs 는 구현할 때 어느 서비스에 둘지 정한다.

## 4. 통신 방식

| From → To | 방식 | 이유 |
|---|---|---|
| Client → 각 서비스 | 동기 HTTP (Gateway 경로 라우팅 — 경로 매칭만, ADR-0024) | 단순 |
| event → point-command(원장) | **비동기 Redis Stream** (consumer group `point-ledger`, ADR-0019) | 피크 트래픽을 원장 DB에 직접 전달하지 않음 (부하 평탄화). point-command 가 자기 속도로 pull |
| point-command·point-query·event → user (인증) | JWT 자체 검증 (공개키) | 요청마다 user-service 호출 없음 |

## 5. 정합성 보장

- **at-least-once 전달 + 멱등 소비** = 사실상 exactly-once 반영
  - Producer: `enable.idempotence=true`, `acks=all`
  - Consumer: `point_ledger.idempotency_key` UNIQUE, 중복 시 무시
- 퀴즈 당첨·출석 보상 모두 즉시 반영 (ADR-0018) → Redis 당첨 기록·출석 비트맵 ↔ 원장을 이벤트 종료 후 **대사(Reconciliation) 배치**로 비교 — *미구현* ([domain-model §4](../03-development/domain-model.md))

## 6. 향후 진화 경로

| 트리거 | 다음 단계 |
|---|---|
| point 모듈의 쓰기 TPS가 DB 한계 근접 | point 모듈 분리 + 원장 DB 분리 |
| 팀이 3개 이상으로 증가 | 도메인별 서비스 소유권 분리 |
| 서비스 간 호출 증가 | Service Mesh(Istio/Linkerd) 검토 |
