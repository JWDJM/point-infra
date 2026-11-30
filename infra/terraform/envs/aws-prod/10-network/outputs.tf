# 20-data, 30-cluster 가 terraform_remote_state 로 읽는다 — 이름을 바꾸면 위 계층이 깨진다

output "vpc_id" {
  description = "VPC ID"
  value       = module.vpc.vpc_id
}

output "vpc_cidr" {
  description = "VPC CIDR"
  value       = module.vpc.vpc_cidr
}

output "public_subnet_ids" {
  description = "Public 서브넷"
  value       = module.vpc.public_subnet_ids
}

output "app_subnet_ids" {
  description = "Private-App 서브넷 (EKS)"
  value       = module.vpc.app_subnet_ids
}

output "data_subnet_ids" {
  description = "Private-Data 서브넷"
  value       = module.vpc.data_subnet_ids
}

output "database_subnet_group" {
  description = "RDS 서브넷 그룹"
  value       = module.vpc.database_subnet_group
}

output "private_route_table_ids" {
  description = "Private-App 라우트 테이블"
  value       = module.vpc.private_route_table_ids
}
