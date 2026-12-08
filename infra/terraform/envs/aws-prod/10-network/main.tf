# prod: 운영 — Multi-AZ, 삭제 보호, 백업 (ADR-0013, 0019)
module "vpc" {
  source       = "../../../modules/aws/vpc"
  name         = local.name
  cluster_name = local.cluster_name
  region       = var.region
  cidr         = "10.10.0.0/16" # network-design §1
  azs          = ["ap-northeast-2a", "ap-northeast-2b", "ap-northeast-2c"]

  public_subnets = ["10.10.0.0/24", "10.10.1.0/24", "10.10.2.0/24"]
  app_subnets    = ["10.10.32.0/19", "10.10.64.0/19", "10.10.96.0/19"]
  data_subnets   = ["10.10.128.0/24", "10.10.129.0/24", "10.10.130.0/24"]

  single_nat_gateway = false # AZ별 NAT
  enable_vpn_gateway = true  # GCP DR HA VPN을 받을 VGW 생성 + App, Data 라우트 전파

  flow_log_retention_days  = 30   # VPC Flow Logs (#252)
  enable_private_endpoints = true # Interface 엔드포인트 + S3 엔드포인트 정책 (#256) — AZ 마다 (interface_endpoint_subnet_count 기본 3)
  tags                     = local.tags
}

# 팀 공용 Terraform 작업 서버 (#232) — 30-cluster plan·apply 를 SSM 으로 접속해 이 서버에서 한다
#   10-network 에 둔다: CI 가 apply 하고, 30-cluster 를 지웠다 다시 만들어도 서버는 남는다
#   EKS 접근(클러스터 SG 443·Access Entry)은 30-cluster 가 이 계층의 output 을 읽어 연다
module "ops_workstation" {
  source       = "../../../modules/aws/ops-workstation"
  name         = local.name
  env          = local.env
  region       = var.region
  vpc_id       = module.vpc.vpc_id
  subnet_id    = module.vpc.app_subnet_ids[0]
  state_bucket = var.state_bucket
  tags         = local.tags
}
