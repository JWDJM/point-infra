# 3-Tier VPC: Public / Private-App(/19, EKS) / Private-Data — docs/01-architecture/network-design.md
# 대역은 환경별 (prod 10.10.0.0/16, dev 10.11.0.0/16 — ADR-0023). envs/aws-<env>/10-network 에서 넘긴다
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0" # AWS provider 6 과 맞춤 (EKS 모듈 v21 이 provider >= 6 필요)

  name = "${var.name}-vpc" # LBC 가 이 Name 태그로 VPC 를 찾는다 (k8s/platform/aws-lbc values vpcTags)
  cidr = var.cidr
  azs  = var.azs

  public_subnets   = var.public_subnets
  private_subnets  = var.app_subnets
  database_subnets = var.data_subnets

  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway # dev true (FinOps), prod false
  one_nat_gateway_per_az = !var.single_nat_gateway

  create_database_subnet_group = true
  # Data 서브넷 전용 라우트 테이블 (0.0.0.0/0 없음 → DB 계층 인터넷 격리).
  # 없으면 모듈이 Data 서브넷을 App 라우트 테이블에 붙여 NAT 경로가 생긴다
  create_database_subnet_route_table = true
  enable_dns_hostnames               = true

  public_subnet_tags = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    "karpenter.sh/discovery"          = var.cluster_name # Karpenter 가 노드를 둘 서브넷
  }

  enable_vpn_gateway                 = var.enable_vpn_gateway
  amazon_side_asn                    = var.vpn_amazon_side_asn
  propagate_private_route_tables_vgw = var.enable_vpn_gateway

  tags = var.tags
}

# RDS → Cloud SQL 응답 경로 (논리 복제, ADR-0020). VPC 모듈에 database 전파 옵션이 없어 직접 추가 (#264)
resource "aws_vpn_gateway_route_propagation" "data" {
  count          = var.enable_vpn_gateway ? length(module.vpc.database_route_table_ids) : 0
  vpn_gateway_id = module.vpc.vgw_id
  route_table_id = module.vpc.database_route_table_ids[count.index]
}

# S3 Gateway 엔드포인트 (무료): 노드 → S3(ECR 이미지 레이어 등) 트래픽이 NAT 를 거치지 않는다
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = concat(module.vpc.private_route_table_ids, module.vpc.database_route_table_ids)
  # 우리 계정 버킷 + AWS 관리 버킷 읽기만 (#256, endpoints.tf). 끄면 null → 기본 정책(전체 허용) 그대로
  policy = var.enable_private_endpoints ? data.aws_iam_policy_document.s3_endpoint.json : null
  tags   = merge(var.tags, { Name = "${var.name}-s3-gw" })
}

# Interface 엔드포인트(sts, eks-auth, secretsmanager, ecr.api, ecr.dkr)와 정책은 endpoints.tf (#256)
