-- Failback 사전 점검 (조회 전용) — RDS 와 Cloud SQL 에서 각각 실행하여 역방향 동기화 착수 가능 여부를 판단한다 (point-infra#279)
-- 실행: psql "host=<호스트> port=5432 dbname=point user=<계정> sslmode=require" -W -f failback-preflight.sql
--   계정: RDS 는 dr_replicator, Cloud SQL 은 postgres (pg_stat_* 일부는 권한이 없으면 빈 결과가 출력되며, 실패가 아니다)
-- 본 파일은 데이터를 변경하지 않는다: 읽기 전용 트랜잭션 내에서 SELECT 만 수행하고 ROLLBACK 한다
-- 정상 기준: docs/06-disaster-recovery/dr-runbook.md §5-1 2단계 표

\set ON_ERROR_STOP 1
\pset pager off
SET TIME ZONE 'Asia/Seoul';
BEGIN TRANSACTION READ ONLY;

\echo '== [A] 접속 DB · 현재 시각'
SELECT current_setting('server_version') AS version, inet_server_addr() IS NOT NULL AS remote, now() AS checked_at;

\echo '== [B] 논리 복제 설정 — wal_level 은 양측 모두 logical 이어야 한다'
SELECT name, setting FROM pg_settings
 WHERE name IN ('wal_level', 'max_replication_slots', 'max_wal_senders', 'max_logical_replication_workers', 'max_worker_processes')
 ORDER BY name;

\echo '== [C] 잔존 복제 객체 — 현재 연결 상태'
SELECT 'publication' AS kind, pubname AS name, NULL::text AS detail FROM pg_publication
UNION ALL
SELECT 'subscription', subname, CASE WHEN subenabled THEN 'enabled' ELSE 'disabled' END FROM pg_subscription
UNION ALL
SELECT 'slot', slot_name, format('active=%s, wal=%s', active, pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)))
  FROM pg_replication_slots
ORDER BY 1, 2;

\echo '== [D] 복제 대상 6개 테이블 — 기본 키 존재 여부(복제 조건) 및 행 수 기록'
SELECT format('%I.%I', n.nspname, c.relname) AS tbl,
       EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = c.oid AND i.indisprimary) AS has_pk,
       c.reltuples::bigint AS approx_rows
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE (n.nspname, c.relname) IN (('users','app_user'), ('users','user_credential'), ('asset','linked_account'),
                                  ('point','point_wallet'), ('point','point_ledger'), ('point','refund_request'))
 ORDER BY 1;

\echo '== [E] 6개 테이블을 참조하는 외래 키 — 초기화(TRUNCATE) 대상에 포함해야 하는 테이블 (12-11 refresh_token 사례)'
SELECT format('%s → %s', conrelid::regclass, confrelid::regclass) AS fk, conname
  FROM pg_constraint
 WHERE contype = 'f'
   AND confrelid IN ('users.app_user'::regclass, 'users.user_credential'::regclass, 'asset.linked_account'::regclass,
                     'point.point_wallet'::regclass, 'point.point_ledger'::regclass, 'point.refund_request'::regclass)
 ORDER BY 1;

\echo '== [F] 앱 계정 로그인 가능 여부 — Cloud SQL 은 DR 중 t, 쓰기 중단 후 f / RDS 는 t'
SELECT rolname, rolcanlogin FROM pg_roles WHERE rolname IN ('user_service', 'point_command', 'point_query') ORDER BY 1;

\echo '== [G] 앱 계정의 현재 접속 수 — 쓰기 중단 확인용 (0 이어야 최종 비교를 시작한다)'
SELECT usename, count(*) FROM pg_stat_activity WHERE usename IN ('user_service', 'point_command') GROUP BY 1 ORDER BY 1;

ROLLBACK;
