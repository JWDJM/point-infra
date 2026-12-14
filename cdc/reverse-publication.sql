-- Failback 역방향 동기화 — Cloud SQL(DR) 측 사전 구성 (dr-runbook §5-1 4단계, ADR-0020 방법 A) — point-infra#279
-- Cloud SQL point DB 에서 관리 계정(postgres = cloudsqlsuperuser)으로 1회 실행한다. 수행자: 사람 (AGENTS §4.1 ③, 사전 계획 댓글 등록 후)
--
-- 목적: DR 기간 중 Cloud SQL 에 기록된 데이터를 RDS 가 수신할 수 있도록 다음을 구성한다
--   1) 역방향 복제 계정 dr_reverse_replicator 생성 (비밀번호는 \password 프롬프트로 입력하며 화면·셸 기록에 남지 않는다)
--   2) 복제 대상 테이블 목록(PUBLICATION) dr_reverse_publication 생성
-- RDS 측 작업(구독 생성·테이블 초기화)은 본 파일에 포함하지 않는다. 운영 DB 데이터 변경 작업이므로 담당자가 작성·실행한다 (dr-runbook §5-1 5단계)
--
-- 정방향(cdc/publication.sql)과의 차이
--   - public.dr_heartbeat 제외: RDS 의 pg_cron 이 1초마다 동일 행을 갱신하므로 수신 시 충돌한다
--   - 계정 권한: rds_replication 대신 REPLICATION 속성 사용 (Cloud SQL 방식)
--
-- 실행 위치: 임시 psql 파드
--   psql "host=<Cloud SQL 사설 IP> port=5432 dbname=point user=postgres sslmode=require" -W -f reverse-publication.sql
-- 전제 조건: 플래그 cloudsql.logical_decoding=on (modules/gcp/cloudsql — 2026-12-14 KST 확인 결과 on)
-- ⚠️ 미검증 항목: Cloud SQL 에서 cloudsqlsuperuser 의 REPLICATION 속성 부여 가능 여부, point_migrator 로 SET ROLE 후
--    PUBLICATION 생성 가능 여부. 최초 실행 시 결과를 본 주석에 기록한다 (promote-prep.sql 과 동일 방식)

\set ON_ERROR_STOP on

-- 1. 역방향 복제 계정 — RDS 구독이 본 계정으로 Cloud SQL 에 접속한다
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'dr_reverse_replicator') THEN
    CREATE ROLE dr_reverse_replicator WITH LOGIN REPLICATION;
  END IF;
END $$;
GRANT USAGE ON SCHEMA users, asset, point TO dr_reverse_replicator;
GRANT SELECT ON users.app_user, users.user_credential, asset.linked_account,   -- 초기 복사(copy_data) 용도
                point.point_wallet, point.point_ledger, point.refund_request
  TO dr_reverse_replicator;

\echo '>> dr_reverse_replicator 비밀번호를 2회 입력한다 (화면 미표시). 이 값은 RDS 구독 생성 시 1회만 사용하며 별도로 저장하지 않는다'
\password dr_reverse_replicator

-- 2. 복제 대상 테이블 — PUBLICATION 은 테이블 소유자(point_migrator)만 생성할 수 있다 (postgres 는 point_migrator 의 멤버, 2026-12-09 확인)
SET ROLE point_migrator;
DROP PUBLICATION IF EXISTS dr_reverse_publication;   -- 재실행 시에도 동일 결과
CREATE PUBLICATION dr_reverse_publication FOR TABLE
  users.app_user, users.user_credential, asset.linked_account,
  point.point_wallet, point.point_ledger, point.refund_request;
RESET ROLE;

-- 3. 결과 확인 (조회 전용)
SELECT rolname, rolcanlogin, rolreplication FROM pg_roles WHERE rolname = 'dr_reverse_replicator';
SELECT pubname, schemaname, tablename FROM pg_publication_tables WHERE pubname = 'dr_reverse_publication' ORDER BY 2, 3;
SHOW wal_level;   -- 정상: logical

-- ──────────────────────────────────────────────────────────────────────────
-- 정리 (dr-runbook §5-1 9단계 — RDS 역방향 구독 삭제 "이후" 실행)
--   RDS 구독 삭제 시 Cloud SQL 의 slot 도 함께 삭제된다. 잔존 시 WAL 이 누적되므로 먼저 확인한다
--   SELECT slot_name, active FROM pg_replication_slots;            -- 정상: 역방향 slot 없음
--   SET ROLE point_migrator; DROP PUBLICATION IF EXISTS dr_reverse_publication; RESET ROLE;
--   DROP ROLE IF EXISTS dr_reverse_replicator;                     -- 미삭제 시 유효한 비밀번호를 가진 접속 계정이 잔존한다
