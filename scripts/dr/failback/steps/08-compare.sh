# 8단계: 최종 비교 — 6개 테이블 지문이 같아야 9단계로 간다
. /fb/pod-lib.sh
SINCE=$(cat /fb/out/since)
psql "$RDSR" -w -X -v since="$SINCE" -f /fb/sql/verify-consistency.sql -o /fb/out/after-rds.txt >/dev/null || fail "RDS 비교 파일"
psql "$CSA" -w -X -v since="$SINCE" -f /fb/sql/verify-consistency.sql -o /fb/out/after-cloudsql.txt >/dev/null || fail "Cloud SQL 비교 파일"
diff /fb/out/after-rds.txt /fb/out/after-cloudsql.txt > /fb/out/after-diff.txt || true
i=0; while :; do
  a=$(fp "$RDSR"); b=$(fp "$CSA")
  [ -n "$a" ] && [ "$a" = "$b" ] && break
  i=$((i+1)); [ $i -ge 6 ] && { echo "  RDS       : $a"; echo "  Cloud SQL : $b"; fail "6개 테이블 지문이 다름 — 9단계로 가지 않는다"; }; sleep 5
done
echo "  지문: $a"
echo "✅ PASS 8단계: 6개 테이블 전체 행 지문 일치"
