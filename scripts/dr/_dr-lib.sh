#!/usr/bin/env bash
# DR 스크립트 공통 — point-infra#279
# 클러스터 내부 일회성 Job 으로 Cloud SQL(Private IP)에 psql 접속할 때 쓰는 값·대기 함수.
#   자격증명은 K8s Secret(ESO 동기화)을 Job 의 envFrom 으로 넣는다 → 값이 셸·로그에 노출되지 않는다 (AGENTS §4).
#   host 는 컨테이너 안에서 DB_URL(jdbc:postgresql://HOST:5432/...) 에서 뽑는다.
# 쓰는 법:  . "$(dirname "$0")/_dr-lib.sh"  → 각 스크립트가 자기 Job YAML 을 apply 한 뒤 dr_wait_job <name>

NS="${DR_NAMESPACE:-point}"
MIGRATOR_SECRET="${MIGRATOR_SECRET:-db-migration-db}"   # ESO: point-dr-db-migration → 이 K8s Secret
PG_IMAGE="${PG_IMAGE:-postgres:16-alpine}"              # psql 클라이언트 (서버와 동일 메이저)
DR_CLUSTER="${DR_CLUSTER:-point-dr-gke}"                # GKE(DR) 클러스터 이름

# dr_get_credentials : GKE 자격증명을 kubeconfig 에 넣는다 (kubectl 쓰기 전에 1회). 위치는 자동 탐색(zonal/regional 무관).
#   gcloud 인증은 호출자(워크플로)가 이미 해 둔 전제 (dr-failover.yml 의 google-github-actions/auth).
dr_get_credentials() {
  local name loc
  read -r name loc <<<"$(gcloud container clusters list --filter="name=${DR_CLUSTER}" --format='value(name,location)' | head -1)"
  [[ -n "${name:-}" ]] || { echo "클러스터 ${DR_CLUSTER} 를 찾을 수 없다 (terraform apply 완료 전?)" >&2; return 1; }
  # --dns-endpoint: 클러스터는 IP 로 오는 접근을 막고 DNS 엔드포인트 + IAM 으로만 연다 (modules/gcp/gke, #173)
  gcloud container clusters get-credentials "${name}" --location="${loc}" --dns-endpoint
}

# dr_wait_namespace [ns] : ns 생성 대기 (ArgoCD wave 0 이 point ns 를 만든다 — promote/record-rpo 가 Job 을 넣기 전).
dr_wait_namespace() {
  local ns="${1:-$NS}" deadline
  deadline=$(( $(date +%s) + ${DR_NS_TIMEOUT:-300} ))
  until kubectl get ns "$ns" >/dev/null 2>&1; do
    [[ $(date +%s) -ge $deadline ]] && { echo "namespace ${ns} 생성 대기 타임아웃 (ArgoCD sync 확인 필요)" >&2; return 1; }
    echo "[wait] namespace ${ns} 대기..."
    sleep 5
  done
}

# dr_wait_job <job-name> : 완료까지 대기, 로그 출력, Job 삭제. 실패/타임아웃이면 로그 남기고 1 반환.
#   backoffLimit 0 인 Job 전제 (실패 시 failed=1 즉시).
dr_wait_job() {
  local job="$1" deadline s f
  deadline=$(( $(date +%s) + ${DR_JOB_TIMEOUT:-900} ))
  while :; do
    s=$(kubectl -n "$NS" get job "$job" -o jsonpath='{.status.succeeded}' 2>/dev/null || true)
    f=$(kubectl -n "$NS" get job "$job" -o jsonpath='{.status.failed}'    2>/dev/null || true)
    [[ "$s" == "1" ]] && break
    if [[ "${f:-0}" =~ ^[0-9]+$ && "${f:-0}" -ge 1 ]]; then
      echo "[${job}] Job 실패" >&2
      kubectl -n "$NS" logs "job/$job" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/stderr}" >&2 || true
      kubectl -n "$NS" delete job "$job" --ignore-not-found >/dev/null 2>&1 || true
      return 1
    fi
    if [[ $(date +%s) -ge $deadline ]]; then
      echo "[${job}] timeout" >&2
      kubectl -n "$NS" logs "job/$job" >&2 2>/dev/null || true
      kubectl -n "$NS" delete job "$job" --ignore-not-found >/dev/null 2>&1 || true
      return 1
    fi
    sleep 5
  done
  kubectl -n "$NS" logs "job/$job" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/stderr}"
  kubectl -n "$NS" delete job "$job" --ignore-not-found >/dev/null 2>&1 || true
}
