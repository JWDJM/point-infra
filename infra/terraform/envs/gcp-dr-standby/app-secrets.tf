# DR 앱 시크릿 "빈 칸" (Secret Manager) + External Secrets 읽기 권한 (#142)
#   AWS modules/aws/app-secrets 와 같은 방식: 이름만 만들고 값은 넣지 않는다 (값을 Terraform 으로 넣으면 state 에 평문으로 남는다)
#   값은 운영자가 AWS 와 같은 값으로 넣는다 — docs/06-disaster-recovery/dr-runbook.md §6
#   키 구성: k8s/platform/external-secrets/README.md
#
# 읽는 쪽: gcp-dr GKE 의 ESO 컨트롤러 KSA(external-secrets/external-secrets)를 IAM principal 로 직접 지정한다
#   (Workload Identity Federation for GKE — GSA·annotation 없음). ClusterSecretStore gcp-sm 은 auth 없이 이 자격 증명을 쓴다
#   GKE 가 아직 없어도 된다: principal 은 프로젝트의 GKE 풀(<프로젝트 ID>.svc.id.goog) 이름으로 정해지고, 클러스터가 생기면 바로 쓴다
#   권한은 이 칸들에만 준다 (프로젝트 전체 secretAccessor 아님)

locals {
  # DR 대상만 (event-service 제외, ADR-0004)
  dr_app_secrets = {
    "db-migration"  = "db-migration Job — point_migrator 계정 (DB_URL·DB_USERNAME·DB_PASSWORD)"
    "user-service"  = "user-service — user_service 계정 + JWT_PRIVATE_KEY"
    "point-command" = "point-command — point_command 계정 + JWT_PUBLIC_KEY (DR 에는 Redis 없음)"
    "point-query"   = "point-query — point_query 계정 + JWT_PUBLIC_KEY"
  }
  eso_principal = "principal://iam.googleapis.com/projects/${data.google_project.this.number}/locations/global/workloadIdentityPools/${var.project_id}.svc.id.goog/subject/ns/external-secrets/sa/external-secrets"
}

data "google_project" "this" {
  project_id = var.project_id
}

# 프로젝트를 같이 쓰므로 destroy 해도 API 는 끄지 않는다
resource "google_project_service" "secretmanager" {
  service            = "secretmanager.googleapis.com"
  disable_on_destroy = false
}

resource "google_secret_manager_secret" "app" {
  for_each = local.dr_app_secrets

  secret_id = "point-dr-${each.key}" # Secret Manager ID 에는 / 를 쓸 수 없다 (AWS 는 point-<env>/<서비스>)
  labels    = merge(local.labels, { service = each.key })
  annotations = {
    description = each.value
  }

  # 서울 리전에만 저장 (DR 리전과 같은 곳)
  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  depends_on = [google_project_service.secretmanager]
}

resource "google_secret_manager_secret_iam_member" "eso_read" {
  for_each = google_secret_manager_secret.app

  secret_id = each.value.id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.eso_principal
}
