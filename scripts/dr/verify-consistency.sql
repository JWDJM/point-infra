-- DR 데이터 정합성 확인 (읽기 전용) — RDS 와 Cloud SQL 에서 각각 실행해 결과를 diff 로 비교한다 (point-infra#279)
--
-- 언제: Failback 전(갈라진 데이터 파악), Failback 동기화 후(일치 확인), 테스트 리셋 전(버릴 데이터 기록)
-- 기준 시각 since: 복제가 멈춘 시각 = Failover [6] 의 last_replicated_at. 이 시각 "이전" 데이터는 양쪽이 같아야 하고,
--                  "이후" 데이터는 한쪽에만 있을 수 있다 (Cloud SQL: DR 중 쓰기 / RDS: AWS 복구 뒤 쓰기)
-- 계정: RDS 는 dr_replicator (복제 대상 7개 테이블 SELECT 만, cdc/publication.sql), Cloud SQL 은 point_migrator 또는 postgres
-- 실행: 임시 psql 파드 (AGENTS §4.1 ③ — 사전 계획 댓글 후). 비밀번호는 -W 프롬프트로만 입력한다
--   psql "host=<호스트> port=5432 dbname=point user=<계정> sslmode=require" -W \
--     -v since='2026-12-11 11:56:15+09' -f verify-consistency.sql > verify-<rds|cloudsql>.txt
--   diff verify-rds.txt verify-cloudsql.txt
-- 판정: [2] 기준 시각 이전 지문이 같다 + [5] 양쪽 drift 0 → 정합. [3]·[4] 는 한쪽에만 있는 데이터 목록 (Failback 때 옮길 대상)
-- 출력에는 개인정보(이메일·이름·비밀번호 해시)를 넣지 않는다 — id·시각·금액·멱등키만
--
-- 이 파일은 데이터를 바꾸지 않는다: 읽기 전용 트랜잭션 안에서 SELECT 만 하고 ROLLBACK 한다

\set ON_ERROR_STOP 1
\pset pager off
\pset footer off
SET TIME ZONE 'Asia/Seoul';
BEGIN TRANSACTION READ ONLY;

\echo '== [0] 실행 정보 (diff 에서 이 블록만 달라야 정상)'
SELECT current_setting('server_version') AS server_version, now() AS checked_at, :'since'::timestamptz AS since;

\echo '== [1] 테이블별 전체 요약 (기준 시각 이후 쓰기가 있으면 다를 수 있다)'
SELECT 'users.app_user'        AS tbl, count(*) AS rows, max(id)      AS max_key, max(created_at) AS last_at FROM users.app_user
UNION ALL SELECT 'users.user_credential', count(*), max(user_id), max(updated_at) FROM users.user_credential
UNION ALL SELECT 'asset.linked_account',  count(*), max(id),      max(created_at) FROM asset.linked_account
UNION ALL SELECT 'point.point_wallet',    count(*), max(user_id), max(updated_at) FROM point.point_wallet
UNION ALL SELECT 'point.point_ledger',    count(*), max(id),      max(created_at) FROM point.point_ledger
UNION ALL SELECT 'point.refund_request',  count(*), max(id),      max(created_at) FROM point.refund_request;

\echo '== [2] 기준 시각 이전 지문 — 양쪽이 반드시 같아야 한다 (복제된 공통 구간)'
-- 지문 = 건수 + 키 해시 합 (순서와 무관, 행이 하나라도 다르면 바뀐다)
SELECT 'point.point_ledger' AS tbl, count(*) AS rows, coalesce(sum(amount), 0) AS amount_sum,
       coalesce(sum(('x' || substr(md5(idempotency_key || ':' || user_id || ':' || amount || ':' || balance_after), 1, 8))::bit(32)::int), 0) AS fingerprint
FROM point.point_ledger WHERE created_at < :'since'::timestamptz
UNION ALL
SELECT 'users.app_user', count(*), 0,
       coalesce(sum(('x' || substr(md5(id || ':' || created_at), 1, 8))::bit(32)::int), 0)
FROM users.app_user WHERE created_at < :'since'::timestamptz
UNION ALL
SELECT 'asset.linked_account', count(*), 0,
       coalesce(sum(('x' || substr(md5(id || ':' || user_id || ':' || institution), 1, 8))::bit(32)::int), 0)
FROM asset.linked_account WHERE created_at < :'since'::timestamptz
UNION ALL
SELECT 'point.refund_request', count(*), 0,
       coalesce(sum(('x' || substr(md5(id || ':' || ledger_id || ':' || status), 1, 8))::bit(32)::int), 0)
FROM point.refund_request WHERE created_at < :'since'::timestamptz;

\echo '== [3] 기준 시각 이후 원장 — 이 DB 에만 있을 수 있는 건 (상대 쪽 결과와 멱등키로 대조)'
SELECT count(*) AS rows_after_since, coalesce(sum(amount), 0) AS amount_sum
FROM point.point_ledger WHERE created_at >= :'since'::timestamptz;
SELECT id, user_id, type, amount, balance_after, idempotency_key, source, created_at
FROM point.point_ledger WHERE created_at >= :'since'::timestamptz
ORDER BY created_at, id
LIMIT 200;

\echo '== [4] 기준 시각 이후 가입 — 이 DB 에만 있을 수 있는 계정 (id·시각만)'
SELECT count(*) AS users_after_since FROM users.app_user WHERE created_at >= :'since'::timestamptz;
SELECT id, created_at FROM users.app_user WHERE created_at >= :'since'::timestamptz ORDER BY id LIMIT 200;

\echo '== [5] 지갑 ↔ 원장 불일치 (drift) — 0 이어야 한다. 지갑 = 사용자별 마지막 원장 balance_after (reconcile-wallet.sql 과 같은 기준, 조회만)'
WITH last_ledger AS (
  SELECT DISTINCT ON (user_id) user_id, balance_after
  FROM point.point_ledger
  ORDER BY user_id, id DESC
)
SELECT count(*) AS drift_count
FROM point.point_wallet w LEFT JOIN last_ledger l USING (user_id)
WHERE w.balance <> coalesce(l.balance_after, 0);
WITH last_ledger AS (
  SELECT DISTINCT ON (user_id) user_id, balance_after
  FROM point.point_ledger
  ORDER BY user_id, id DESC
)
SELECT w.user_id, w.balance AS wallet_balance, coalesce(l.balance_after, 0) AS ledger_balance
FROM point.point_wallet w LEFT JOIN last_ledger l USING (user_id)
WHERE w.balance <> coalesce(l.balance_after, 0)
ORDER BY w.user_id
LIMIT 200;

\echo '== [6] 복제 heartbeat (Cloud SQL 은 승격 뒤 멈춘 값이 정상)'
SELECT id, ts FROM public.dr_heartbeat;

ROLLBACK;
