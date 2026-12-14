# 4단계: Cloud SQL 역방향 발행 + 역방향 복제 계정 (비밀번호는 run.sh 가 만든 1회용 ~/.pw_rev)
. /fb/pod-lib.sh
printf '%s\n%s\n' "$(cat ~/.pw_rev)" "$(cat ~/.pw_rev)" | psql "$CSA" -w -X -v ON_ERROR_STOP=1 -f /fb/sql/reverse-publication.sql > /fb/out/reverse-publication.txt 2>&1 || { cat /fb/out/reverse-publication.txt; fail "역방향 발행 생성"; }
[ "$(q "$CSA" "SELECT rolreplication FROM pg_roles WHERE rolname='dr_reverse_replicator'")" = t ] || fail "dr_reverse_replicator REPLICATION 아님"
[ "$(q "$CSA" "SELECT count(*) FROM pg_publication_tables WHERE pubname='dr_reverse_publication'")" = 6 ] || fail "발행 테이블 6개 아님"
echo "✅ PASS 4단계: Cloud SQL 역방향 발행(6개 테이블) + 복제 계정 생성"
