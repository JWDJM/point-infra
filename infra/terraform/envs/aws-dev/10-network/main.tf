# dev: 개발·검증 — 비용 최소, 30-cluster 는 작업 후 destroy 가능
module "vpc" {
  source       = "../../../modules/aws/vpc"
  name         = local.name
  cluster_name = local.cluster_name
  region       = var.region
  cidr         = "10.11.0.0/16" # network-design §1
  azs          = ["ap-northeast-2a", "ap-northeast-2b", "ap-northeast-2c"]

  public_subnets = ["10.11.0.0/24", "10.11.1.0/24", "10.11.2.0/24"]
  app_subnets    = ["10.11.32.0/19", "10.11.64.0/19", "10.11.96.0/19"]
  data_subnets   = ["10.11.128.0/24", "10.11.129.0/24", "10.11.130.0/24"]

  single_nat_gateway = true # NAT 1개 (FinOps)

  enable_private_endpoints        = true    # Interface 엔드포인트 + S3 엔드포인트 정책 (#256) — dev 먼저, 확인 후 prod
  interface_endpoint_subnet_count = 1       # Interface 엔드포인트 ENI 1개 AZ 에만 (비용)
  dns_firewall_mode               = "block" # DNS Firewall: 허용 목록 밖은 NODATA — ALERT 관찰(CNAME 신뢰·NTP 보충) 후 전환 (#255)
  log_archive_to_s3               = true    # Flow Logs·DNS 쿼리 로그를 로그 아카이브 S3 에도 (#459)
  tags                            = local.tags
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
