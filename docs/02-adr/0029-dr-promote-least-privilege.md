# ADR-0029: DR 승격을 상시 superuser 없이 point_migrator 최소권한으로 수행
- 상태: Proposed · 날짜: 2026-12-10 KST
- 관련: ADR-0003 (Pilot Light), ADR-0010 (DR 독립성), ADR-0011 (승인 기반 Failover), ADR-0020 (논리 복제), ADR-0024·0025 (db-migration·서비스 계정)
- 논의·구현: #279 (코드는 #279 에서 선구현, 본 ADR 로 사후 문서화·비준 요청)

## 맥락
- `promote-cloudsql.sh promote` 는 승격 때 **관리자급 SQL** 이 필요하다: 구독 해제(`DISABLE` → `SET slot_name=NONE` → `DROP SUBSCRIPTION`)와 앱 계정 LOGIN 전환(`user_service`·`point_command`·`point_query` 는 평시 NOLOGIN, ADR-0025).
- Cloud SQL 은 Private IP(`10.30.0.0/20`) 전용 → 승격 SQL 은 GKE 생성 후 **클러스터 내부 일회성 Job** 에서 psql 로 실행한다 (dr-runbook §2). 그 Job 이 쓸 **DB 자격**이 있어야 한다.
- 가장 쉬운 길은 `cloudsqlsuperuser` 자격을 Secret 으로 클러스터에 넣는 것이지만, **상시 관리자 자격이 클러스터에 상주**하는 보안 표면이 생긴다.

## 결정 (제안)
**새 관리자 Secret 을 만들지 않고, 평시에도 LOGIN 이며 이미 Secret(`point-dr-db-migration`)을 가진 `point_migrator` 에게 "승격에 딱 필요한 최소 권한" 만 Cloud SQL 에 미리 부여한다.**

- `scripts/dr/promote-prep.sql` (Cloud SQL 전용, 운영자 ③ 1회):
  `ALTER ROLE point_migrator CREATEROLE;` + `GRANT user_service, point_command, point_query TO point_migrator WITH ADMIN OPTION;`
  → migrator 가 승격 Job 에서 앱 계정 `LOGIN` 전환을 수행한다 (PG16: LOGIN 속성 변경은 superuser 가 아니어도 CREATEROLE + 대상 role ADMIN 이면 가능).
- `fix-sequences.sql`·`reconcile-wallet.sql` 은 migrator 가 스키마·테이블 소유자라 그대로 수행 가능.
- **구독 해제는 폴백(수동)**: Cloud SQL 은 non-superuser 로의 구독 소유권 이전을 막는다 (`ALTER SUBSCRIPTION ... OWNER TO` → **ERROR 42501**, 2026-12-10 실 `point-dr-pg` 실측). 따라서 구독 해제만 운영자가 `cloudsqlsuperuser` 로 수동 실행한다. 실장애 시 구독은 RDS 미응답으로 이미 죽어 있어 Failback 1단계에서 정리하고, 리허설 시엔 승격 전 운영자가 수동 `DISABLE` 한다. `promote-cloudsql.sh` 는 migrator 로 teardown 을 시도하고 실패하면 WARN 을 남기고 넘어간다.
- **RDS(운영)에는 적용하지 않는다.** 이 권한 확대는 Cloud SQL(DR)에서만 필요하므로 `scripts/db/app-roles.sql`(양쪽 공용)이 아니라 DR 전용 `promote-prep.sql` 로 분리한다.

## 고려한 대안
| 대안 | 장점 | 단점 | 기각/채택 |
|---|---|---|---|
| A. `point-dr-db-admin` Secret(cloudsqlsuperuser)을 ESO 로 클러스터에 상주 | 승격 전 과정(구독 해제 포함) 완전 자동 | **상시 관리자 자격이 클러스터에 상주**(보안 표면), 새 Secret·ESO·IAM·③ 값 주입·팀 머지 필요 | 기각 (보안·운영 부담) |
| B. 승격 SQL 전부 운영자 수동(psql) | 추가 권한 없음 | 승격 자동화가 깨짐, "승인 후 콘솔 0회"(dr-runbook) 위배, 감사·속도 저하 | 기각 |
| **C. point_migrator 최소권한(본 결정)** | 상시 superuser 없음, 기존 Secret 재사용, LOGIN·시퀀스·지갑 보정 자동 | 구독 해제만 운영자 수동(폴백), migrator 권한 Cloud SQL 한정 소폭 확대 | **채택** |

## 결과
- (+) 관리자(cloudsqlsuperuser) 자격을 클러스터에 상시 두지 않는다 — 보안 표면 최소.
- (+) 승격의 대부분(앱 계정 LOGIN·시퀀스·지갑 보정)이 기존 migrator Secret 만으로 자동 실행된다.
- (−) 구독 해제 한 단계는 운영자 수동으로 남는다 (Cloud SQL 제약, 42501). 상시 superuser 는 이 폴백에서도 클러스터에 들어가지 않는다.
- (−) `point_migrator` 가 Cloud SQL 에서 CREATEROLE + 3개 앱 role ADMIN 을 갖는다(권한 확대). 단 superuser 가 아니고 그 3개 role 에만 ADMIN 이며, 접속 경로는 AWS app 서브넷 → VPN 으로 한정(ADR-0025).

## 후속 과제
- 구독 해제 자동화 재검토: Cloud SQL 이 non-superuser 구독 소유를 지원하게 되면(또는 대체 방법 확인 시) 폴백 제거.
- `switch-dns.sh`(ADR-0016 확정 후)·`dr-failback.yml`(#279).
