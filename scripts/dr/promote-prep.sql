-- DR 승격 사전 준비 (Cloud SQL 에서만 1회, 관리 계정=cloudsqlsuperuser 로 실행) — point-infra#279
--
-- 목적: 상시 superuser 자격을 클러스터에 두지 않고(= 새 admin Secret 없이) promote 를 자동화한다 (설계 C).
--   promote-cloudsql.sh 의 승격 Job 은 평시에도 LOGIN 인 point_migrator 계정(기존 Secret point-dr-db-migration)으로
--   접속해 구독 해제·앱 계정 LOGIN·보정을 수행한다. 그러려면 migrator 에게 그 작업에 "딱 필요한" 권한만 미리 준다.
--
-- 왜 app-roles.sql 이 아니라 여기인가:
--   scripts/db/app-roles.sql 은 RDS·Cloud SQL 양쪽에서 돈다 (ADR-0020). 거기에 CREATEROLE 등을 넣으면
--   운영 RDS 의 migrator 권한까지 커진다. 이 확대는 DR(Cloud SQL) 에서만 필요하므로 분리한다.
--
-- 누가·언제: 사람(운영자)만, AGENTS §4.1 ③ 절차. 평시 준비 1회 + 구독을 다시 만든 뒤(Failback 7단계)마다.
--   비밀번호·시크릿 값을 다루지 않으므로 ③ 중에서도 가벼운 작업이다 (셸 기록에 민감값 없음).
--
-- 멱등: 여러 번 실행해도 안전하다 (CREATEROLE/ADMIN/OWNER 를 같은 값으로 다시 설정).
--
-- ⚠️ 검증 필요(§6.4): Cloud SQL PG16 에서 non-superuser(point_migrator)가 구독을 소유하고 pg_create_subscription
--   을 받을 수 있는지는 공식 문서로 단정하기 어렵다 (cdc/subscription.sql:7 과 같은 미확인 지점).
--   → dev 인스턴스에서 아래 3·4 번이 통과하는지 먼저 실측한다. 거부되면 "폴백"(파일 끝) 을 따른다.

\set ON_ERROR_STOP on

-- 1. 앱 계정 LOGIN 전환 권한: CREATEROLE + 대상 role 에 ADMIN OPTION
--    (PG16: 다른 role 의 LOGIN 속성 변경은 superuser 가 아니어도 CREATEROLE + 그 role 의 ADMIN 이면 된다.
--     LOGIN 은 non-superuser 가 못 바꾸는 예외(SUPERUSER/CREATEDB/REPLICATION/BYPASSRLS)에 들어가지 않는다.)
ALTER ROLE point_migrator CREATEROLE;
GRANT user_service, point_command, point_query TO point_migrator WITH ADMIN OPTION;

-- 2. 구독 해제 권한: 구독을 migrator 가 소유하게 한다
--    (PG16: ALTER/DROP SUBSCRIPTION 은 소유자면 가능. 소유권 이전은 현 소유자=cloudsqlsuperuser 가 여기서 1회 수행.
--     OWNER TO 실행 조건 = 실행자가 DB CREATE 권한 보유 + 새 소유자로 SET ROLE 가능 — migrator 는 DB CREATE 보유.)
--    non-superuser 소유 구독이 계속 적용(apply)되려면 pg_create_subscription 이 필요할 수 있어 함께 부여한다.
GRANT pg_create_subscription TO point_migrator;   -- ⚠️ Cloud SQL 이 거부하면 폴백 (파일 끝)
ALTER SUBSCRIPTION dr_subscription OWNER TO point_migrator;   -- ⚠️ 통과 여부를 dev 에서 실측

-- 3. 확인용 조회 (출력만 — 변경 없음)
SELECT rolname, rolcreaterole FROM pg_roles WHERE rolname = 'point_migrator';
SELECT subname, subowner::regrole AS owner, subenabled FROM pg_subscription WHERE subname = 'dr_subscription';

-- ──────────────────────────────────────────────────────────────────────────
-- 폴백 (위 2번을 Cloud SQL 이 거부할 때):
--   1·2 중 "구독 소유권 이전"만 빼고 1번(LOGIN 전환 권한)만 적용한다.
--   그러면 promote-cloudsql.sh 는 앱 계정 LOGIN·fix-sequences·reconcile-wallet 까지 migrator 로 자동 수행하고,
--   구독 해제(DISABLE/SET slot_name=NONE/DROP) 한 단계만 운영자가 cloudsqlsuperuser 로 수동 실행한다
--   (어차피 Failback 1단계에서 운영자가 RDS slot 을 정리하므로 운영 모델과 일관).
--   이 경우에도 상시 superuser 자격은 클러스터에 들어가지 않는다.
