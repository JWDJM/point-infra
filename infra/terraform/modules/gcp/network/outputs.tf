# 출력 값 정의

output "network_id" {
  description = "VPC ID (projects/.../global/networks/...)"
  value       = google_compute_network.this.id
}

output "network_name" {
  description = "VPC 이름"
  value       = google_compute_network.this.name
}

output "subnet_name" {
  description = "노드 서브넷 이름"
  value       = google_compute_subnetwork.this.name
}

output "pods_range_name" {
  description = "GKE ip_allocation_policy.cluster_secondary_range_name 에 넣을 값"
  value       = google_compute_subnetwork.this.secondary_ip_range[0].range_name
}

output "services_range_name" {
  description = "GKE ip_allocation_policy.services_secondary_range_name 에 넣을 값"
  value       = google_compute_subnetwork.this.secondary_ip_range[1].range_name
}

output "ingress_ip" {
  description = "dr-ingress-ip (Global Static IP)"
  value       = google_compute_global_address.ingress.address
}

output "psa_connection" {
  description = "PSA 연결 — Cloud SQL 이 이게 만들어진 뒤에 생성돼야 한다 (depends_on 용)"
  value       = google_service_networking_connection.psa.id
}

output "router_name" {
  description = "Cloud Router 이름 (HA VPN BGP 에서 재사용)"
  value       = google_compute_router.this.name
}
