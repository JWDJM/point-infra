# ADR-0025: 평시 Cloud SQL 마이그레이션을 EKS 의 db-migration Job 으로 HA VPN 경유 선적용
- 상태: **Accepted** (2026-12-09 KST, #313)
- 날짜: 2026-11-29 KST (제안)
- 대체: 없음 (ADR-0020 의 "Flyway 를 Cloud SQL 에도 적용" 을 실행 방법까지 정한다)
- 관련: ADR-0003 (Pilot Light), ADR-0010 (DR 독립성), ADR-0020 (논리 복제), ADR-0024 (db-migration Job·서비스 계정)
- 논의: #64

## 맥락
- 논리 복제(ADR-0020)는 **DDL·시퀀스·계정·GRANT 를 복제하지 않는다.** 그래서 스키마 변경은 RDS 와 Cloud SQL 양쪽에 각각 적용해야 한다 (`cdc/README.md`).
- 지금 `db-migration` Job(#63)은 EKS 에서 **RDS 에만** 돈다. 평시 GCP 에는 GKE 가 없고(Pilot Light, ADR-0003), Cloud SQL 은 Private IP(`10.30.0.0/20`) 전용이라 GitHub-hosted runner 에서도 접속할 수 없다. → **평시에 Cloud SQL 에 마이그레이션을 적용할 실행 경로가 없다.**
- 새 테이블·컬럼이 **RDS 에 먼저** 생기면 RDS 가 보내는 변경을 Cloud SQL 구독이 적용하지 못해 **복제가 멈춘다** → 복제 지연이 쌓여 RPO ≤ 5초 목표가 깨진다. 추가형 DDL 은 **구독자(Cloud SQL)에 먼저** 적용돼야 한다.
- 이미 있는 것: HA VPN 은 논리 복제를 위해 **양방향 경로**로 설계돼 있다 — Cloud SQL 이 RDS 에 접속하고, AWS 는 Cloud Router 커스텀 광고로 `10.30.0.0/20` 을 받는다 (network-design §3). 즉 AWS 쪽에서 Cloud SQL Private IP 로 가는 길은 복제 설계에 이미 포함돼 있다.
- DR 시에는 이미 해결돼 있다: GKE 의 `db-migration` Job 이 승격된 Cloud SQL 에 누락분을 적용한다 (#63).

## 결정
**EKS 에서 같은 `db-migration` 이미지를 Cloud SQL 대상 Job 으로 한 번 더 돌린다. Cloud SQL Job 이 성공해야 RDS Job 이 돈다.**

| 순서 (ArgoCD sync-wave) | Job | 대상 | 계정 |
|---|---|---|---|
| -1 | `db-migration-cloudsql` | Cloud SQL Private IP (HA VPN 경유) | Cloud SQL 의 `point_migrator` |
| 0 | `db-migration` (기존) | RDS | RDS 의 `point_migrator` |
| 1 | 서비스 (user·point-command·point-query) | — | 서비스 계정 |

### 세부 원칙
1. **같은 이미지·같은 SQL.** 마이그레이션 원본은 `db-migration` 모듈 하나 (ADR-0024). 두 Job 은 Secret(`DB_URL`)만 다르다 — `db-migration-cloudsql-db` / `db-migration-db`.
2. **순서를 파이프라인이 강제한다.** wave -1 이 실패하면 RDS 마이그레이션과 서비스 배포가 진행되지 않는다 → RDS 가 Cloud SQL 보다 앞서는 상태가 생기지 않는다.
3. **V 파일은 추가형 변경만 자동 적용한다** (테이블·컬럼·인덱스 추가, NULL 허용 컬럼, 기본값). 컬럼 삭제·이름 변경·타입 축소 같은 **파괴형 변경은 순서가 반대**(RDS 가 먼저 그 컬럼을 보내지 않아야 Cloud SQL 에서 지울 수 있음)라 이 경로로 내보내지 않는다 → Expand → Migrate → Contract 로 나누고, Contract 는 별도 절차(RDS 먼저 → 복제 따라잡음 확인 → Cloud SQL)로 운영자가 진행한다.
4. **새 테이블의 복제 등록**은 마이그레이션과 별개로 남는다: RDS `ALTER PUBLICATION dr_publication ADD TABLE …` → Cloud SQL `ALTER SUBSCRIPTION dr_subscription REFRESH PUBLICATION` (github-workflow "DB 테이블 추가" 절차). 자동화는 후속.
5. **Cloud SQL 의 `point_migrator` 만 평시 LOGIN.** 앱 계정(user_service·point_command·point_query)은 그대로 평시 NOLOGIN. 마이그레이션 계정은 DDL·GRANT 만 하고 업무 데이터에 쓰지 않는다 (Flyway 이력 `public.flyway_schema_history` 는 복제 대상이 아님). "평시 쓰기는 구독 apply 만" 원칙의 **명시적 예외**다.
6. **GRANT 도 해결된다.** `afterMigrate.sql` 이 Cloud SQL 에서도 매번 돌아 서비스 계정 권한이 양쪽에 맞춰진다 (계정 자체는 `scripts/db/app-roles.sql` 로 양쪽에 미리 생성).
7. **ADR-0010 과 충돌하지 않는다.** 이 경로는 **평시** 경로다 (AWS 가 살아 있을 때만 필요). DR 경로(AWS 장애)는 지금처럼 GKE 의 `db-migration` Job 이 Cloud SQL 에 직접 적용하며 AWS 를 참조하지 않는다. `overlays/gcp-dr` 에는 `db-migration-cloudsql` 을 넣지 않는다.
8. **VPN 장애 시 우회.** wave -1 이 계속 실패하면 배포 전체가 멈춘다. 긴급 배포가 필요하면 `overlays/aws-prod` 에서 `db-migration-cloudsql` 을 빼는 PR 로 우회하되(GitOps), **그 배포에 DDL 이 있으면 Cloud SQL 복제가 멈춘다는 위험을 PR 에 기록**하고 VPN 복구 직후 다시 넣어 따라잡게 한다. DDL 없는 배포라면 영향 없음 (Flyway 는 적용할 V 파일이 없으면 검증만 한다).

## 고려한 대안
| 대안 | 장점 | 단점 | 기각 이유 |
|---|---|---|---|
| **A. EKS Job 이 HA VPN 경유로 Cloud SQL 에 적용** | 새 GCP 리소스 없음(Pilot Light 유지), 같은 이미지·SQL, Cloud SQL 먼저 순서를 ArgoCD wave 로 강제, 이미 설계된 VPN 경로 재사용 | VPN 이 끊기면 배포가 멈춤(우회 절차 필요), Cloud SQL 마이그레이션 계정 평시 LOGIN, 평시 경로가 AWS 에 의존 | **채택** — 평시에는 AWS 가 살아 있으므로 의존이 문제가 되지 않음 |
| B. GCP Cloud Run Job (Direct VPC egress) | AWS 와 완전히 독립, 실행할 때만 과금 | 새 실행 환경·IAM·Terraform(gcp-dr-standby) 추가, RDS(ArgoCD)와 Cloud SQL(Actions) 두 파이프라인 사이의 순서를 따로 맞춰야 함 | 순서 보장이 어렵고 구성 요소가 늘어남. A 가 막히면(예: VPN 경로 설계 변경) 재검토 |
| C. Cloud Build private pool | GCP 관리형, VPC 피어링 | B 와 같은 순서 문제 + private pool 비용·설정 | B 와 같음 |
| D. GCP 상시 VM 에 self-hosted runner | 단순 | 상시 VM — Pilot Light 비용 원칙과 맞지 않음, 패치·보안 관리 | 비용·운영 부담 |
| E. 운영자가 수동으로 `psql`/Flyway 실행 | 추가 구성 없음 | 잊으면 복제 중단, 순서를 사람이 지켜야 함, 감사 기록 없음 | 지금의 공백 그 자체 |

## 결과
- (+) 추가형 스키마 변경이 Cloud SQL 에 항상 먼저 적용된다 → 마이그레이션 때문에 복제가 멈추지 않는다.
- (+) 서비스 계정 GRANT 가 양쪽에서 같아진다 (`afterMigrate.sql`).
- (+) 새 인프라 없이 기존 Job·이미지·VPN 경로를 재사용한다.
- (−) HA VPN 장애가 배포를 막는다 → 우회 절차(원칙 8)와 VPN 터널 알람이 필요하다.
- (−) Cloud SQL 마이그레이션 계정이 평시에 LOGIN 상태다 → 계정 권한을 DDL 로 한정하고 접속은 AWS app 서브넷 → VPN 경로로만.
- (−) 파괴형 DDL 은 자동 경로 밖이다 → 수동 절차가 남는다.

## 후속 과제 (#313 sub-issue)
1. **k8s**: `base/db-migration` 을 Cloud SQL 대상으로도 쓸 수 있게 (Kustomize Component 또는 두 번째 Job), `overlays/aws-prod` 에 `db-migration-cloudsql`(Sync hook, wave -1 — VPN·Cloud SQL 은 prod 만, ADR-0023), ExternalSecret `db-migration-cloudsql-db`(sync-wave -2 — implementation-status §5 의 hook·Secret 순서 주의)
2. **DB 계정**: `scripts/db/app-roles.sql` 에 "Cloud SQL 은 point_migrator 만 LOGIN" 옵션 (지금은 `-v login=` 하나로 전체를 정함)
3. **네트워크** — ✅ 완료 (2026-12-08 KST, #264·#265·#310): AWS app 서브넷(`10.10.32.0/19` 등) → Cloud SQL `10.30.0.0/20` 5432 경로 — Cloud Router 가 받은 AWS 경로를 PSA 피어링으로 export, AWS 라우팅 테이블에 `10.30.0.0/20` → VPN
4. **규칙·문서**: point-backend AGENTS.md 에 "V 파일은 추가형만, 파괴형은 Contract 절차", `cdc/README.md`·github-workflow "DB 테이블 추가" 행·dr-runbook 갱신
5. **모니터링**: Cloud SQL 구독 apply 오류(`pg_stat_subscription_stats`)·복제 지연 알람, VPN 터널 상태 알람 (observability)
