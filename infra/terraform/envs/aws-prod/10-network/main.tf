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
  tags               = local.tags
}
