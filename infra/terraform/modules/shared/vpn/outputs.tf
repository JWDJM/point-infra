# 출력 값 정의 — PSK·터널 공인 IP 는 출력하지 않는다 (CI 로그·PR 코멘트에 찍히지 않게)
output "ha_vpn_gateway_name" {
  description = "GCP HA VPN 게이트웨이 이름"
  value       = google_compute_ha_vpn_gateway.this.name
}

output "vpn_connection_ids" {
  description = "AWS VPN 연결 ID 2개 (상태 확인용)"
  value       = aws_vpn_connection.this[*].id
}

output "tunnel_names" {
  description = "GCP VPN 터널 이름 4개 (상태 확인용)"
  value       = google_compute_vpn_tunnel.this[*].name
}
