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

# 공용 작업 서버 (#232) — 30-cluster 가 EKS 접근을 열 때 읽는다
output "ops_role_arn" {
  description = "작업 서버 역할 ARN (EKS Access Entry 관리자)"
  value       = module.ops_workstation.role_arn
}

output "ops_security_group_id" {
  description = "작업 서버 SG (EKS 클러스터 SG 443 인바운드 대상)"
  value       = module.ops_workstation.security_group_id
}

output "ops_instance_id" {
  description = "SSM 접속 대상 — aws ssm start-session --target <id>"
  value       = module.ops_workstation.instance_id
}

output "vgw_id" {
  description = "VGW ID — envs/shared-vpn (#265) 이 읽는다"
  value       = module.vpc.vgw_id
}

output "nat_public_ips" {
  description = "NAT EIP — alb_ingress_cidrs 에 넣을 부하 발생기 출발 IP (#375)"
  value       = module.vpc.nat_public_ips
  sensitive   = true # public 레포의 CI 로그에 IP 를 남기지 않는다. 작업 서버에서 point-tf 10-network output 으로 본다
}

output "load_generator_instance_ids" {
  description = "부하 발생기 SSM 접속 대상 — aws ssm start-session --target <id>"
  value       = module.load_generator.instance_ids
}

output "fis_region_outage_template_id" {
  description = "DR 리전 장애 주입 FIS 템플릿 ID (#438) — 시작·중지는 사람만 (AGENTS §4.1)"
  value       = module.dr_fault_injection.experiment_template_id
}
