-- DR 승격 사전 준비 (Cloud SQL 에서만 1회, 관리 계정=cloudsqlsuperuser 로 실행) — point-infra#279
--
-- 목적: 상시 superuser 자격을 클러스터에 두지 않고(= 새 admin Secret 없이) promote 를 자동화한다 (설계 C).
--   promote-cloudsql.sh 의 승격 Job 은 평시에도 LOGIN 인 point_migrator 계정(기존 Secret point-dr-db-migration)으로
--   접속해 앱 계정 LOGIN·시퀀스·지갑 보정을 수행한다. 그러려면 migrator 에게 그 작업에 "딱 필요한" 권한만 미리 준다.
--
-- 왜 app-roles.sql 이 아니라 여기인가:
--   scripts/db/app-roles.sql 은 RDS·Cloud SQL 양쪽에서 돈다 (ADR-0020). 거기에 CREATEROLE 등을 넣으면
--   운영 RDS 의 migrator 권한까지 커진다. 이 확대는 DR(Cloud SQL) 에서만 필요하므로 분리한다.
--
-- 누가·언제: 사람(운영자)만, AGENTS §4.1 ③ 절차. 평시 준비 1회 + 구독을 다시 만든 뒤(Failback 7단계)마다.
--   비밀번호·시크릿 값을 다루지 않으므로 ③ 중에서도 가벼운 작업이다 (셸 기록에 민감값 없음).
--
-- 멱등: 여러 번 실행해도 안전하다.

\set ON_ERROR_STOP on

-- 앱 계정 LOGIN 전환 권한: CREATEROLE + 대상 role 에 ADMIN OPTION
--   (PG16: 다른 role 의 LOGIN 속성 변경은 superuser 가 아니어도 CREATEROLE + 그 role 의 ADMIN 이면 된다.
--    LOGIN 은 non-superuser 가 못 바꾸는 예외(SUPERUSER/CREATEDB/REPLICATION/BYPASSRLS)에 들어가지 않는다.)
--   → 이걸로 promote-cloudsql.sh 가 migrator 로 ALTER ROLE user_service/point_command/point_query LOGIN 을 자동 수행.
--   ✅ 2026-12-10 실 Cloud SQL(point-dr-pg) 실측: 통과 (rolcreaterole=true, 3개 role 모두 admin_option=true).
ALTER ROLE point_migrator CREATEROLE;
GRANT user_service, point_command, point_query TO point_migrator WITH ADMIN OPTION;

-- 확인용 조회 (출력만 — 변경 없음)
SELECT rolname, rolcreaterole FROM pg_roles WHERE rolname = 'point_migrator';
SELECT g.rolname AS granted_role, m.admin_option
  FROM pg_auth_members m JOIN pg_roles r ON r.oid = m.member JOIN pg_roles g ON g.oid = m.roleid
  WHERE r.rolname = 'point_migrator' ORDER BY g.rolname;

-- ──────────────────────────────────────────────────────────────────────────
-- 구독 해제 권한은 migrator 에게 줄 수 없다 (Cloud SQL 제약 — 실측 확정)
--   ❌ 2026-12-10 실측: ALTER SUBSCRIPTION dr_subscription OWNER TO point_migrator
--      → ERROR 42501 "permission denied to change owner of subscription".
--      Cloud SQL 의 cloudsqlsuperuser 는 진짜 superuser 가 아니라 non-superuser 로의 구독 소유권 이전을 막는다.
--      (GRANT pg_create_subscription 도 같은 맥락에서 신뢰 불가 → 둘 다 쓰지 않는다.)
--
--   → 폴백(채택): 구독 해제(DISABLE → SET slot_name=NONE → DROP)만 운영자가 cloudsqlsuperuser 로 수동 실행한다.
--      promote-cloudsql.sh 는 이를 migrator 로 시도하고 실패 시 건너뛰며 WARN 을 남긴다 (자동 승격은 그대로 진행).
--      실장애: 구독은 RDS 미응답으로 이미 죽어 있어 그대로 두고 Failback 1단계에서 정리.
--      리허설(AWS 생존): 아래를 운영자가 수동 실행해 복제를 멈춘 뒤 승격한다 (dr-runbook §2, 7단계 폴백).
--
--        ALTER SUBSCRIPTION dr_subscription DISABLE;
--        ALTER SUBSCRIPTION dr_subscription SET (slot_name = NONE);  -- RDS slot 삭제 시도 방지 (ADR-0020)
--        DROP SUBSCRIPTION dr_subscription;
--
--   상시 superuser 자격은 이 폴백에서도 클러스터에 들어가지 않는다 (수동 1단계만 사람이 수행).
