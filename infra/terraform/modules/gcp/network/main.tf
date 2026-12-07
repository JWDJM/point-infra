# GCP VPC, dr-gke 서브넷(+secondary pod/svc 범위), Private Service Access(10.30.0.0/20), Global Static IP(dr-ingress-ip),
# TODO(#171): 프론트 DR 정적호스팅(GCS + LB +CDN)

# VPC
resource "google_compute_network" "this" {
  name                    = "${var.name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

# Subnet
resource "google_compute_subnetwork" "this" {
  name          = "${var.name}-subnet"
  region        = var.region
  network       = google_compute_network.this.id
  ip_cidr_range = var.subnet_cidr

  secondary_ip_range {
    range_name    = "${var.name}-pods" # GKE 에서 이 "이름"으로 지정한다
    ip_cidr_range = var.pods_cidr
  }
  secondary_ip_range {
    range_name    = "${var.name}-services"
    ip_cidr_range = var.services_cidr
  }

  # 공인 IP 없는 VM 도 Google API(Artifact Registry, Cloud SQL Admin 등)에 접근 가능
  # → AWS 에서 VPC Endpoint 로 하는 일을 체크박스 하나로
  private_ip_google_access = true
}

# Router
resource "google_compute_router" "this" {
  name    = "${var.name}-router"
  region  = var.region
  network = google_compute_network.this.id

  #  HA VPN 의 BGP 설정
  bgp {
    asn = var.router_asn # 우리(GCP) 쪽 ASN. AWS VGW 는 64512

    # 기본(DEFAULT)은 "내 서브넷"만 광고 → Cloud SQL 이 있는 PSA 대역(피어링 너머)은 빠진다
    # CUSTOM 으로 바꾸고 PSA 대역을 직접 추가해야 AWS 가 10.30.x.x 로 오는 길을 안다
    advertise_mode    = "CUSTOM"
    advertised_groups = ["ALL_SUBNETS"] # 서브넷 + 보조 대역(파드·서비스)
    advertised_ip_ranges {
      range       = var.psa_cidr
      description = "Cloud SQL (Private Service Access)"
    }
  }
}

# static IP for ingress LB
resource "google_compute_global_address" "ingress" {
  name   = "dr-ingress-ip"
  labels = var.labels

  # Route 53 Secondary 레코드에 등록된 IP — 바뀌면 DR DNS 가 틀어진다 (AGENTS 레포 규칙, #281)
  lifecycle {
    prevent_destroy = true
  }
}

# Firewall
resource "google_compute_firewall" "allow_internal" {
  name      = "${var.name}-allow-internal"
  network   = google_compute_network.this.id
  direction = "INGRESS"

  source_ranges = [var.subnet_cidr, var.pods_cidr, var.services_cidr]

  allow { protocol = "tcp" }
  allow { protocol = "udp" }
  allow { protocol = "icmp" }
}

# Private Service Access (PSA) 
resource "google_compute_global_address" "psa" {
  name          = "${var.name}-psa"
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = split("/", var.psa_cidr)[0]
  prefix_length = tonumber(split("/", var.psa_cidr)[1])
  network       = google_compute_network.this.id
  labels        = var.labels
}

resource "google_service_networking_connection" "psa" {
  network                 = google_compute_network.this.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.psa.name]
}

# PSA 피어링에 "내 VPC 가 배운 경로(= VPN 으로 받은 AWS VPC 대역)"를 내보낸다
#   이게 없으면 Cloud SQL 이 AWS 로 응답을 돌려보낼 경로를 몰라서, 요청은 가는데 응답이 안 온다
#   (광고는 "AWS → Cloud SQL" 방향, export 는 "Cloud SQL → AWS" 방향 — 둘 다 있어야 왕복)
resource "google_compute_network_peering_routes_config" "psa" {
  peering              = google_service_networking_connection.psa.peering
  network              = google_compute_network.this.name
  export_custom_routes = true
  import_custom_routes = false
}
