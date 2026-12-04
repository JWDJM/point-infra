# GKE Standard, Workload Identity, 노드풀(user-service·point-command·point-query 용 소형 On-Demand, ADR-0024). 장애 시에만 생성
# docs/04-infrastructure/terraform-guide.md 참조
data "google_project" "this" {}

# ─────────────────────────────────────────────────────────────
# ① 노드 서비스 계정 (= EKS 노드 IAM 역할)
#    기본값(Compute 기본 SA)은 "편집자" 권한이라 너무 넓다 → 최소 권한 SA 를 직접 만든다
# ─────────────────────────────────────────────────────────────
resource "google_service_account" "node" {
  account_id   = "${var.name}-node" # 6~30자, 소문자
  display_name = "${var.name} node"
}

resource "google_project_iam_member" "node" {
  for_each = toset([
    "roles/logging.logWriter",       # 노드 로그 → Cloud Logging
    "roles/monitoring.metricWriter", # 메트릭 → Cloud Monitoring
    "roles/artifactregistry.reader", # 이미지 pull (= AmazonEC2ContainerRegistryReadOnly)
  ])
  project = data.google_project.this.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.node.email}"
}

# ─────────────────────────────────────────────────────────────
# ② 클러스터 (컨트롤 플레인) — 생성 약 5~10분
# ─────────────────────────────────────────────────────────────
resource "google_container_cluster" "this" {
  name     = var.name
  location = var.zone # zone 을 주면 zonal, 리전을 주면 regional(컨트롤 플레인 3중화)

  network    = var.network
  subnetwork = var.subnetwork

  # 기본 노드 풀 없이 클러스터만 만들고, 노드는 ③ 에서 따로 관리
  #   예전 관례: remove_default_node_pool = true + initial_node_count = 1 (만들고 바로 삭제)
  #   1.36.4-gke.1469000+ 부터는 deprecated → initial_node_count 를 생략하면 기본 풀을 아예 안 만든다

  # VPC-native: 파드·서비스가 서브넷의 "보조 대역"에서 IP 를 받는다
  ip_allocation_policy {
    cluster_secondary_range_name  = var.pods_range_name
    services_secondary_range_name = var.services_range_name
  }

  # 노드에 공인 IP 없음 → 인터넷은 Cloud NAT 경유 (EKS 노드가 Private-App 서브넷 + NAT 인 것과 같음)
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false # API 서버는 공인 주소 유지 (IP 기반 접근은 막고 DNS 엔드포인트 + IAM 으로만)
    master_ipv4_cidr_block  = var.master_ipv4_cidr
  }
  # CI(GitHub Actions)는 IP 가 고정이 아니라 IP 허용 목록 대신 IAM 으로 접근 (#173 설계 결정 2)
  control_plane_endpoints_config {
    dns_endpoint_config {
      allow_external_traffic = true
    }
  }
  # 빈 블록 = 공인 IP 로 오는 접근 전부 차단
  master_authorized_networks_config {
  }

  # Workload Identity: 파드가 GCP API 를 부를 때 쓰는 신원 (= EKS Pod Identity)
  workload_identity_config {
    workload_pool = "${data.google_project.this.project_id}.svc.id.goog"
  }

  # Gateway API 컨트롤러 켜기 — EKS 에선 LBC + IAM + Helm 이 필요했던 일을 한 줄로
  gateway_api_config {
    channel = "CHANNEL_STANDARD"
  }

  release_channel {
    channel = "REGULAR" # 버전을 직접 고정하지 않고 채널에 맡김 (EKS 는 버전을 명시했다)
  }

  # 복구 후 destroy 하는 클러스터 → false (provider 기본값은 true)
  deletion_protection = false
  resource_labels     = var.labels
}

# ─────────────────────────────────────────────────────────────
# ③ 노드 풀 (= aws_eks_node_group)
# ─────────────────────────────────────────────────────────────
resource "google_container_node_pool" "default" {
  name       = "${var.name}-default"
  cluster    = google_container_cluster.this.id
  location   = var.zone
  node_count = var.node_count

  node_config {
    machine_type    = var.machine_type
    disk_size_gb    = 30
    service_account = google_service_account.node.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"] # 실제 권한은 위 IAM 역할로 제한

    # 노드의 메타데이터 서버를 Workload Identity 용으로 (파드가 노드 SA 를 훔쳐 쓰지 못하게)
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    resource_labels = var.labels
  }

  management {
    auto_repair  = true # 고장 노드 자동 교체
    auto_upgrade = true # release_channel 에 맞춰 자동 업그레이드
  }
  depends_on = [google_project_iam_member.node]
}
