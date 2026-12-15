#!/usr/bin/env bash
# Failback 데이터 단계 실행기 — AWS 공용 작업 서버에서 실행된다 (ADR-0031, point-infra#543)
#   호출: dr-failback.yml → SSM Run Command(AWS-RunShellScript, root) → 이 스크립트 (워크플로와 같은 커밋)
#   usage: run.sh check | return | smoke | resubscribe | cleanup | reopen
#
#   check       파드 생성 → 비밀번호 준비 → 2단계 사전 점검 · 3단계 RDS 단독 데이터 확인 · 4단계 역방향 발행
#   return      5·6단계 역방향 구독·초기 복사 → 7단계 쓰기 중단 → 8단계 최종 비교 → 9단계 정리   (DNS 는 워크플로가 이어서)
#   smoke       10단계 뒤 AWS 스모크 (로그인·잔액·내역) — prod ALB 는 허용 IP 만 받아 runner 가 아니라 이 서버에서 한다 (#553)
#   resubscribe 12단계 정방향 복제 재구성 — ② 의 9단계 완료 표시가 있어야 한다
#   cleanup     파드 삭제 (13단계)
#   reopen      비상용 — 7단계 뒤 실패로 멈출 때 Cloud SQL 앱 계정 로그인을 되살려 GCP 서비스 쓰기를 다시 연다
#
# 비밀번호는 Secrets Manager 에서 받아 kubectl exec 의 stdin 으로만 파드 파일(~/.pw_*, ~/.pgpass)에 넣는다
#   — 명령줄 인자·환경 변수·로그에 남기지 않는다. 이 스크립트는 set -x 를 쓰지 않는다
# 필요한 환경 변수: CS_HOST (Cloud SQL 사설 IP — 워크플로가 gcloud 로 조회해 넘긴다)
set -euo pipefail

STAGE="${1:?usage: run.sh check|return|smoke|resubscribe|cleanup|reopen}"
CS_HOST="${CS_HOST:?CS_HOST (Cloud SQL 사설 IP) 필요}"
RDS_INSTANCE="${RDS_INSTANCE:-point-prod-pg}"
CLUSTER="${EKS_CLUSTER:-point-prod-eks}"
SECRET_REPLICATOR="${SECRET_REPLICATOR:-point-prod/dr-replicator}"
SECRET_CLOUDSQL="${SECRET_CLOUDSQL:-point-prod/dr-cloudsql-admin}"
NS=default
POD=dr-failback
PG_IMAGE=postgres:16-alpine
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "${HERE}/../../.." && pwd)"
OUT_DIR=/var/lib/point-failback   # 3·8단계 비교 파일을 서버에 남긴다 (Postmortem)

export HOME="${HOME:-/root}"
[ -f /etc/profile.d/point.sh ] && . /etc/profile.d/point.sh
export AWS_REGION="${AWS_REGION:-ap-northeast-2}" AWS_DEFAULT_REGION="${AWS_DEFAULT_REGION:-ap-northeast-2}"

KCFG="$(mktemp)"; trap 'rm -f "$KCFG"' EXIT
aws eks update-kubeconfig --name "$CLUSTER" --kubeconfig "$KCFG" >/dev/null
k() { kubectl --kubeconfig "$KCFG" -n "$NS" "$@"; }

log() { echo "[failback $(TZ=KST-9 date +%T) KST] $*"; }
die() { echo "❌ FAIL: $* — 여기서 멈춘다. dr-runbook §5-1 'FAIL 대응표' 를 본다"; exit 1; }

step() {   # 파드 안에서 단계 스크립트 실행 (파드에 복사해 둔 /fb/steps/<파일>)
  log "── $1"
  k exec -i "$POD" -- sh /fb/steps/"$1"
}

# ② 는 한 번 끝난 단계를 다시 실행하지 않는다 — job 을 다시 실행(re-run)하면 실패한 단계부터 이어진다
#   (예: 9단계까지 끝나고 DNS 전환에서 실패 → re-run 하면 5~9 는 건너뛰고 DNS 부터)
step_once() {
  # 표시 파일이 없을 때 kubectl 이 찍는 "command terminated with exit code 1" 은 오류가 아니라 가린다 (2>/dev/null)
  if k exec "$POD" -- test -f "/fb/out/done-$1" 2>/dev/null; then log "── $1 (이미 완료 — 건너뜀)"; return; fi
  step "$1"
  k exec "$POD" -- touch "/fb/out/done-$1"
}

require_pod() {
  [ "$(k get pod "$POD" -o jsonpath='{.status.phase}' 2>/dev/null)" = Running ] \
    || die "임시 파드 ${POD} 가 없다 — ① 점검 job 부터 다시 실행 (5단계 이후라면 FAIL 대응표)"
}

# Secrets Manager 값 → 파드 파일 (stdin 으로만 전달, 출력하지 않는다)
put_secret() {   # <secret-id> <json 키> <파드 안 경로>
  aws secretsmanager get-secret-value --secret-id "$1" --query SecretString --output text \
    | jq -j --arg k "$2" '.[$k] // empty' \
    | k exec -i "$POD" -- sh -c "umask 077; cat > $3"
  k exec "$POD" -- sh -c "[ -s $3 ]" || die "Secrets Manager ${1} 의 '${2}' 값이 비어 있다"
}

setup_pod() {
  log "임시 파드 ${POD} 생성 (${NS})"
  k delete pod "$POD" --ignore-not-found --wait=true >/dev/null
  k run "$POD" --restart=Never --image="$PG_IMAGE" --command -- sleep 21600 >/dev/null   # 6시간 뒤 스스로 끝난다
  k wait --for=condition=Ready "pod/$POD" --timeout=180s >/dev/null

  log "단계 스크립트·SQL 복사 (이 워크플로와 같은 커밋)"
  local stage_dir; stage_dir="$(mktemp -d)"
  mkdir -p "$stage_dir/fb/sql" "$stage_dir/fb/steps" "$stage_dir/fb/out"
  cp "$HERE/pod-lib.sh" "$stage_dir/fb/"
  cp "$HERE"/steps/*.sh "$stage_dir/fb/steps/"
  for f in scripts/dr/failback-preflight.sql scripts/dr/verify-consistency.sql cdc/reverse-publication.sql \
           cdc/reverse-subscription.sql scripts/dr/fix-sequences.sql scripts/dr/reconcile-wallet.sql \
           cdc/subscription.sql scripts/dr/promote-prep.sql; do
    cp "$REPO/$f" "$stage_dir/fb/sql/"
  done
  tar -C "$stage_dir" -cf - fb | k exec -i "$POD" -- tar -xf - -C /
  rm -rf "$stage_dir"

  log "접속 주소 (RDS 는 describe 로 조회)"
  local rds_host rds_admin rds_secret
  read -r rds_host rds_admin rds_secret < <(aws rds describe-db-instances --db-instance-identifier "$RDS_INSTANCE" \
    --query 'DBInstances[0].[Endpoint.Address,MasterUsername,MasterUserSecret.SecretArn]' --output text)
  [ -n "$rds_host" ] && [ "$rds_secret" != None ] || die "RDS ${RDS_INSTANCE} 주소·마스터 비밀번호 secret 조회 실패"
  printf 'CS_HOST=%s\nRDS_HOST=%s\nRDS_ADMIN=%s\n' "$CS_HOST" "$rds_host" "$rds_admin" \
    | k exec -i "$POD" -- sh -c 'cat > /fb/env'

  log "비밀번호 3개 (Secrets Manager → 파드 파일) + 역방향 1회용 비밀번호 생성"
  # shellcheck disable=SC2088 # ~ 는 파드 안 sh 에서 펼친다 (파드의 HOME)
  put_secret "$SECRET_CLOUDSQL" password '~/.pw_cs'
  # shellcheck disable=SC2088
  put_secret "$rds_secret" password '~/.pw_rdsadmin'
  # shellcheck disable=SC2088
  put_secret "$SECRET_REPLICATOR" password '~/.pw_rep'
  k exec -i "$POD" -- sh -s <<'EOF'
set -e; umask 077; . /fb/env
head -c 18 /dev/urandom | base64 | tr -d '/+=\n' > ~/.pw_rev
esc() { sed -e 's/\\/\\\\/g' -e 's/:/\\:/g' "$1"; }
{ printf '%s:5432:point:postgres:%s\n'          "$CS_HOST"  "$(esc ~/.pw_cs)"
  printf '%s:5432:point:%s:%s\n'                "$RDS_HOST" "$RDS_ADMIN" "$(esc ~/.pw_rdsadmin)"
  printf '%s:5432:point:dr_replicator:%s\n'     "$RDS_HOST" "$(esc ~/.pw_rep)"; } > ~/.pgpass
EOF
  step 01-login.sh
}

# AWS 보상 consumer 가 DR 깃발을 보는지 (깃발이 gcp 인 동안 RDS 에 보상을 쓰지 않게 — point-backend#82)
check_consumer_gate() {
  local cms cm url=""
  cms=$(kubectl --kubeconfig "$KCFG" -n point get deploy point-command -o jsonpath='{.spec.template.spec.containers[0].envFrom[*].configMapRef.name}')
  for cm in $cms; do
    url=$(kubectl --kubeconfig "$KCFG" -n point get configmap "$cm" -o jsonpath='{.data.DR_FLAG_URL}' 2>/dev/null || true)
    [ -n "$url" ] && break
  done
  [ -n "$url" ] || die "AWS point-command 에 DR_FLAG_URL 이 없다 — 보상 consumer 가 RDS 에 먼저 쓸 수 있어 진행하지 않는다"
  log "AWS 보상 consumer DR 깃발 연동 확인"
}

save_out() {   # 파드의 비교 파일을 서버에 보관
  local d; d="$OUT_DIR/$(TZ=KST-9 date +%Y%m%d)"
  mkdir -p "$d"; chmod 700 "$OUT_DIR"
  k exec "$POD" -- tar -cf - -C /fb out | tar -xf - -C "$d"
  log "비교 파일 보관: 작업 서버 ${d}/out"
}

case "$STAGE" in
  check)
    check_consumer_gate
    setup_pod
    step 02-preflight.sh
    step 03-rds-only.sh
    save_out
    step 04-reverse-pub.sh
    log "✅ ① 점검 완료 — ② 복귀 job 을 승인하면 5~10단계가 멈추지 않고 이어진다"
    ;;
  return)
    require_pod
    if ! k exec "$POD" -- test -f /fb/out/done-09-cleanup.sh 2>/dev/null; then
      k exec "$POD" -- sh -c '[ -s ~/.pw_rev ] && [ -s /fb/out/since ]' || die "① 점검 결과(역방향 비밀번호·기준 시각)가 파드에 없다 — ① 부터 다시"
    fi
    step_once 05-reverse-sub.sh
    step_once 07-stop-writes.sh
    step_once 08-compare.sh
    step_once 09-cleanup.sh
    save_out
    log "✅ 5~9단계 완료 — 워크플로가 이어서 DNS 를 AWS 로 바꾼다 (10단계)"
    ;;
  smoke)
    bash "$HERE/smoke-aws.sh"
    ;;
  resubscribe)
    require_pod
    # ③ 부터 이어서 하는 실행(mode=resume-resubscribe)도 여기서 막는다 — ② 의 5~9단계가 끝난 파드에서만
    k exec "$POD" -- test -f /fb/out/done-09-cleanup.sh 2>/dev/null \
      || die "② 의 9단계 완료 표시가 파드에 없다 — ② 복귀가 끝나지 않았다"
    step_once 12-resubscribe.sh
    ;;
  reopen)
    # 비상용: 7단계(쓰기 중단) 뒤 8·9단계가 실패해 Failback 을 멈출 때 — GCP 서비스 쓰기를 다시 연다 (FAIL 대응표)
    require_pod
    step reopen-writes.sh
    ;;
  cleanup)
    k delete pod "$POD" --ignore-not-found --wait=true >/dev/null
    log "✅ 임시 파드 ${POD} 삭제"
    ;;
  *) die "알 수 없는 단계: $STAGE" ;;
esac
