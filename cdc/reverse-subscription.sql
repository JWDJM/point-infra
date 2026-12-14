-- Failback 역방향 동기화 — RDS(운영) 측 테이블 초기화·역방향 구독 (dr-runbook §5-1 5단계, 9단계 정리) — point-infra#493
-- AGENTS §4 예외(point-infra#521): 본 파일은 AI 가 작성할 수 있으나, 팀원 1명 이상의 PR 승인 후 머지하고, 실행은 사람 또는 사람이 승인한 워크플로만 한다
--   실행 경로: 승인된 dr-failback.yml ② 복귀 job 이 작업 서버 임시 파드에서 실행 (scripts/dr/failback/steps/05-reverse-sub.sh, ADR-0031)
-- 수행자: AWS DB 담당 + 확인자 (AGENTS §4.1 ③ — 실행 전 사전 계획 댓글, 실행 후 결과 댓글)
--
-- 목적: RDS 의 복제 대상 테이블을 비운 뒤 Cloud SQL 의 dr_reverse_publication 을 구독하여, DR 기간 데이터를 포함한
--       Cloud SQL 의 전체 데이터를 RDS 로 초기 복사(copy_data)하고 이후 변경을 계속 수신한다
--
-- 실행 순서 (안전 장치: 접속·인증 확인이 끝나기 전에는 데이터를 지우지 않는다)
--   0) 사전 확인 — 조건 불충족 시 아무것도 변경하지 않고 중단
--   1) 구독을 "중지 상태"로 생성 — Cloud SQL 접속·비밀번호·발행 확인, Cloud SQL 에 slot 생성. 실패 시 데이터 변경 없음
--   2) 복제 대상 테이블 TRUNCATE (한 트랜잭션)
--   3) 구독 활성화 — 이 시점부터 초기 복사 시작
--
-- 실행 위치: 임시 psql 파드 (dr-runbook §5-1 준비), RDS 관리 계정(rds_superuser)으로 접속
--   psql "host=<RDS 엔드포인트> port=5432 dbname=point user=<RDS 관리 계정> sslmode=require" -W \
--        -v cs_host=<Cloud SQL 사설 IP> -f reverse-subscription.sql
--   - dr_reverse_replicator 비밀번호는 실행 중 입력 칸으로 받는다 (화면 미표시). 명령줄·파일·셸 기록에 쓰지 않는다
--   - 비밀번호에 공백·작은따옴표·역슬래시를 쓰지 않는다 (접속 문자열이 깨진다)
--
-- 전제 조건 (dr-runbook §5-1)
--   - 1단계: AWS 보상 consumer 정지 (REWARD_STREAM_ENABLED=false 또는 replicas 0)
--   - 2단계: RDS 의 정방향 slot dr_subscription 삭제 완료 — 남아 있으면 TRUNCATE 가 정방향으로 전파될 수 있어 0) 에서 중단한다
--   - 3단계: RDS 단독 기록 추출(verify-consistency since=last_replicated_at) 완료 — 본 파일 실행 후에는 복구할 수 없다
--   - 4단계: Cloud SQL 에서 cdc/reverse-publication.sql 실행 완료
--
-- 비우는 테이블 (point-backend db/migration 기준, 2026-12-14 KST 확인)
--   - 복제 대상 6개: users.app_user, users.user_credential, asset.linked_account,
--                    point.point_wallet, point.point_ledger, point.refund_request
--   - 외래 키로 위 테이블을 참조하는 비복제 테이블: users.refresh_token (→ users.app_user)
--     → RDS 의 로그인 유지 토큰이 모두 삭제되어 전환 후 사용자는 다시 로그인한다 (DR 기간 토큰은 Cloud SQL 에만 있다)
--   - 제외: public.dr_heartbeat (RDS 가 계속 갱신하며 역방향 복제 대상이 아니다)
--   - CASCADE 는 사용하지 않는다. 목록 밖 테이블이 참조하면 오류로 중단되며, 이때는 failback-preflight.sql [E] 로 확인 후 목록을 고친다
--
-- ⚠️ 미검증 항목 (최초 실행 시 결과를 본 주석에 기록한다)
--   - RDS 관리 계정이 point_migrator 로 SET ROLE 가능한지 — TRUNCATE 와 구독 적용(PostgreSQL 16 은 테이블 소유자로 전환하여 적용)에 필요.
--     0) 에서 확인하며 불가하면 중단한다
--   - RDS → Cloud SQL 5432 접속 (VPN 경로·RDS 아웃바운드는 2026-12-14 KST 설정 확인, 실제 접속은 미확인) — 1) 에서 확인된다

\set ON_ERROR_STOP on

\if :{?cs_host}
\else
  \echo '중단: -v cs_host=<Cloud SQL 사설 IP> 를 지정하지 않았다 (변경 없음)'
  \quit
\endif

-- ──────────────────────────────────────────────────────────────────────────
-- 0) 사전 확인 — 하나라도 불충족이면 예외로 중단 (변경 없음)
DO $$
BEGIN
  IF current_database() <> 'point' THEN
    RAISE EXCEPTION '접속 DB 가 point 가 아니다: %', current_database();
  END IF;
  IF EXISTS (SELECT 1 FROM pg_replication_slots) THEN
    RAISE EXCEPTION 'RDS 에 replication slot 이 남아 있다 — dr-runbook §5-1 2단계(정방향 slot 삭제)를 먼저 완료한다';
  END IF;
  IF EXISTS (SELECT 1 FROM pg_subscription WHERE subname = 'dr_reverse_subscription') THEN
    RAISE EXCEPTION 'dr_reverse_subscription 이 이미 있다 — 이전 실행 결과를 확인한다 (재실행하지 않는다)';
  END IF;
  IF NOT pg_has_role(current_user, 'point_migrator', 'SET') THEN
    RAISE EXCEPTION '현재 계정(%)이 point_migrator 로 SET ROLE 할 수 없다 — TRUNCATE·구독 적용이 실패하므로 중단한다', current_user;
  END IF;
END $$;

\echo '>> 앱 계정 접속 수 (참고: 0 이 아니면 AWS 앱이 RDS 에 연결되어 있다. 쓰기가 없는지 확인자와 확인한다)'
SELECT usename, count(*) FROM pg_stat_activity
WHERE usename IN ('user_service', 'point_command', 'point_query') GROUP BY 1;

-- ──────────────────────────────────────────────────────────────────────────
-- 1) 구독을 중지 상태로 생성 — 접속·인증·발행 확인. 여기서 실패하면 데이터는 그대로다
\echo '>> dr_reverse_replicator 비밀번호 입력 (cdc/reverse-publication.sql 실행 시 정한 값, 화면 미표시)'
\! stty -echo
\prompt 'dr_reverse_replicator 비밀번호: ' pw
\! stty echo
\set cs_conninfo 'host=' :cs_host ' port=5432 dbname=point user=dr_reverse_replicator sslmode=require password=' :pw

CREATE SUBSCRIPTION dr_reverse_subscription
  CONNECTION :'cs_conninfo'
  PUBLICATION dr_reverse_publication
  WITH (enabled = false, copy_data = true);   -- Cloud SQL 에 slot 'dr_reverse_subscription' 이 생긴다. 복사는 3) 에서 시작

\unset pw
\unset cs_conninfo

-- ──────────────────────────────────────────────────────────────────────────
-- 2) 복제 대상 테이블 비우기 (한 트랜잭션 — 실패 시 전부 취소)
BEGIN;
SET LOCAL ROLE point_migrator;
TRUNCATE users.app_user, users.user_credential, users.refresh_token, asset.linked_account,
         point.point_wallet, point.point_ledger, point.refund_request;
COMMIT;

-- ──────────────────────────────────────────────────────────────────────────
-- 3) 구독 활성화 — 초기 복사 시작
ALTER SUBSCRIPTION dr_reverse_subscription ENABLE;

-- 결과 확인 (조회 전용)
SELECT subname, subenabled FROM pg_subscription WHERE subname = 'dr_reverse_subscription';   -- 정상: t
SELECT srrelid::regclass, srsubstate FROM pg_subscription_rel ORDER BY 1;                    -- 6줄. r = 복사 완료 (dr-runbook §5-1 6단계)

-- ──────────────────────────────────────────────────────────────────────────
-- 정리 (dr-runbook §5-1 9단계 — 8단계 최종 비교 일치 "이후" 한 줄씩 실행)
--   DROP SUBSCRIPTION dr_reverse_subscription;      -- Cloud SQL 의 slot 도 함께 삭제된다 (Cloud SQL 접속 가능 상태여야 한다)
--   SELECT count(*) FROM pg_subscription;            -- 정상: 0
--   이어서 scripts/dr/fix-sequences.sql → scripts/dr/reconcile-wallet.sql, Cloud SQL 쪽은 cdc/reverse-publication.sql 하단 정리
