output "vpc_id" {
  description = "VPC ID"
  value       = module.vpc.vpc_id
}

output "vpc_cidr" {
  description = "VPC CIDR"
  value       = module.vpc.vpc_cidr_block
}

output "public_subnet_ids" {
  description = "Public 서브넷 ID"
  value       = module.vpc.public_subnets
}

output "app_subnet_ids" {
  description = "Private-App 서브넷 ID (EKS)"
  value       = module.vpc.private_subnets
}

output "data_subnet_ids" {
  description = "Private-Data 서브넷 ID (Redis)"
  value       = module.vpc.database_subnets
}

output "database_subnet_group" {
  description = "RDS 서브넷 그룹 이름"
  value       = module.vpc.database_subnet_group_name
}

output "private_route_table_ids" {
  description = "Private-App 라우트 테이블 (VPN 경로 전파용)"
  value       = module.vpc.private_route_table_ids
}

output "vgw_id" {
  description = "VGW ID (enable_vpn_gateway = false 면 null)"
  value       = module.vpc.vgw_id
}

output "database_route_table_ids" {
  description = "Private-Data 라우트 테이블 (VPN 경로 전파용)"
  value       = module.vpc.database_route_table_ids
}

output "nat_public_ips" {
  description = "NAT EIP — VPC 안에서 인터넷으로 나갈 때의 출발 IP (부하 발생기 → ALB 허용 IP, #375)"
  value       = module.vpc.nat_public_ips
}
