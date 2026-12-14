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

  flow_log_retention_days  = 30      # VPC Flow Logs (#252)
  enable_private_endpoints = true    # Interface 엔드포인트 + S3 엔드포인트 정책 (#256) — AZ 마다 (interface_endpoint_subnet_count 기본 3)
  dns_firewall_mode        = "block" # DNS Firewall: 허용 목록 밖은 NODATA — dev ALERT 관찰·BLOCK 확인 후 같은 목록으로 (#255)
  # 서비스 자체 도메인 — VPC 안의 부하 발생기(k6)가 ALB 로 요청하려면 이름이 풀려야 한다 (#372)
  # storage.googleapis.com: point-command 가 DR 깃발(GCS 공개 객체)을 읽는다 — 깃발이 aws 일 때만 보상 consumer 동작 (ADR-0031)
  dns_firewall_extra_domains = ["alliwant.store", "*.alliwant.store", "storage.googleapis.com"]
  log_archive_to_s3          = true # Flow Logs·DNS 쿼리 로그를 로그 아카이브 S3 에도 (#459)
  tags                       = local.tags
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

# 부하 발생기 (#375) — 평소 0대. 부하 테스트 기간에만 늘리는 PR → CI apply, 끝나면 0 으로 되돌린다
#   ALB 는 NAT EIP 로 들어오는 요청만 받으므로 nat_public_ips 를 alb_ingress_cidrs 에 사람이 추가한다 (terraform-guide "부하 발생기")
module "load_generator" {
  source         = "../../../modules/aws/load-generator"
  name           = local.name
  region         = var.region
  vpc_id         = module.vpc.vpc_id
  subnet_ids     = slice(module.vpc.app_subnet_ids, 0, 2) # AZ 2개
  instance_count = 2                                      # [임시] 2026-12-14 부하 테스트 Round 6 (#372). 끝나면 0 으로 되돌린다
  tags           = local.tags
}

# DR 리전 장애 주입 (#438) — FIS 템플릿만 둔다 (실행은 사람만, AGENTS §4.1 · #442)
#   public·app·data 서브넷 전부 = 서울 리전 장애 재현. 실험 중에는 작업 서버 접속도 끊길 수 있다
module "dr_fault_injection" {
  source = "../../../modules/aws/dr-fault-injection"
  name   = local.name
  region = var.region
  subnet_groups = {
    public = module.vpc.public_subnet_ids
    app    = module.vpc.app_subnet_ids
    data   = module.vpc.data_subnet_ids
  }
  tags = local.tags
}
