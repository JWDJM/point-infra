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
  tags               = local.tags
}
