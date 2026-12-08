output "ha_vpn_gateway_name" {
  description = "GCP HA VPN 게이트웨이 이름"
  value       = module.vpn.ha_vpn_gateway_name
}

output "vpn_connection_ids" {
  description = "AWS VPN 연결 ID 2개 (상태 확인용)"
  value       = module.vpn.vpn_connection_ids
}

output "tunnel_names" {
  description = "GCP VPN 터널 이름 4개 (상태 확인용)"
  value       = module.vpn.tunnel_names
}
