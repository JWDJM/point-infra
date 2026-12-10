# GKE 노드 서비스 계정 (= EKS 노드 IAM 역할) — 평시에 미리 만든다 (#295)
#   gcp-dr-compute 가 만들면 DR SA 에 프로젝트 IAM 관리 권한(projectIamAdmin)이 필요해진다 → 바인딩까지 여기서 끝내고 compute 는 email 만 참조
#   기본값(Compute 기본 SA)은 "편집자" 권한이라 너무 넓다 → 최소 권한 SA
#   프로젝트 IAM 바인딩이라 CI apply SA 로는 못 만든다 → 사람이 ⑤(1) 절차로 -target apply
resource "google_service_account" "gke_node" {
  account_id   = "point-dr-gke-node"
  display_name = "point-dr-gke node"
  description  = "gcp-dr-compute GKE 노드 풀 (로그·메트릭 쓰기, AR 이미지 pull)"

  depends_on = [google_project_service.this]
}

resource "google_project_iam_member" "gke_node" {
  for_each = toset([
    "roles/logging.logWriter",       # 노드 로그 → Cloud Logging
    "roles/monitoring.metricWriter", # 메트릭 → Cloud Monitoring
    "roles/artifactregistry.reader", # 이미지 pull (= AmazonEC2ContainerRegistryReadOnly)
  ])

  project = var.project_id
  role    = each.value
  member  = google_service_account.gke_node.member
}
