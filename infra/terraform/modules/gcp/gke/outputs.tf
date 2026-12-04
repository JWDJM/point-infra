# 출력 값 정의
output "cluster_name" {
  description = "GKE 클러스터 이름"
  value       = google_container_cluster.this.name
}

output "location" {
  description = "GKE 클러스터 리전/존"
  value       = google_container_cluster.this.location
}

output "dns_endpoint" {
  description = "GKE 클러스터 DNS 엔드포인트 (kubectl 접근용)"
  value       = google_container_cluster.this.control_plane_endpoints_config[0].dns_endpoint_config[0].endpoint
}
