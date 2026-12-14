# prod: 운영 — Multi-AZ, 삭제 보호, 백업 (ADR-0013, 0019)
locals {
  network = data.terraform_remote_state.network.outputs
  data    = data.terraform_remote_state.data.outputs
}

module "eks" {
  source       = "../../../modules/aws/eks"
  name         = local.name
  cluster_name = local.cluster_name
  vpc_id       = local.network.vpc_id
  subnet_ids   = local.network.app_subnet_ids

  api_allowed_cidrs       = var.api_allowed_cidrs
  alb_ingress_cidrs       = var.alb_ingress_cidrs
  alb_https_ingress_cidrs = var.alb_https_ingress_cidrs
  # Route 53 헬스체크(ALB 응답 확인 → 실패 시 점검 페이지, ADR-0030 #508). global/aws/dns 헬스체크 regions 와 같은 3개 리전 대역
  # 출처: https://ip-ranges.amazonaws.com/ip-ranges.json service ROUTE53_HEALTHCHECKS (2026-12-14 KST 기준)
  # 실측(2026-12-14 KST, VPC flow log REJECT): 헬스체크 요청은 GLOBAL 대역 15.177.0.0/18 에서 온다 — 리전 대역만으로는 시간 초과
  alb_http_healthcheck_cidrs = [
    "15.177.0.0/18",                         # GLOBAL
    "54.248.220.0/26", "54.250.253.192/26",  # ap-northeast-1
    "54.251.31.128/26", "54.255.254.192/26", # ap-southeast-1
    "54.252.254.192/26", "54.252.79.128/26", # ap-southeast-2
  ]
  # 사람 관리자(tfvars) + 공용 작업 서버 역할(10-network, #232)
  admin_principal_arns = concat(var.admin_principal_arns, compact([try(local.network.ops_role_arn, null)]))

  # system 노드그룹 = 컨트롤러 전용 (ADR-0022). 앱 노드는 Karpenter NodePool (k8s/platform/karpenter)
  system_instance_types = ["t3.medium"]
  system_min_size       = 2
  system_max_size       = 4
  system_desired_size   = 2
  log_retention_days    = 30

  # ESO 는 이 환경의 앱 비밀 칸만 읽는다 (dev ESO 는 prod 비밀을 못 읽는다)
  eso_secret_arns = values(local.data.app_secret_arns)
  tags            = local.tags
}

module "karpenter" {
  source       = "../../../modules/aws/karpenter"
  cluster_name = module.eks.cluster_name
  tags         = local.tags
}

# ArgoCD + root Application(root-aws-<env> → k8s/argocd/aws-<env>). 그 위는 Git 이 채운다 (ADR-0009)
# system 노드그룹과 Karpenter 권한이 먼저 있어야 ArgoCD 파드가 뜨고, 이어서 Karpenter 컨트롤러가 뜬다
# 계정 ID 는 apply 시점에 읽는다 — 코드·Git 에 쓰지 않는다 (#100)
data "aws_caller_identity" "current" {}

module "argocd" {
  source         = "../../../modules/aws/argocd-bootstrap"
  env            = local.env
  git_repo_url   = var.git_repo_url
  image_registry = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com"
  labels         = local.tags
  # 공용 작업 서버(#232)에서 실행할 때 helm 이 EKS API 에 닿으려면 서버 → 클러스터 443 규칙이 먼저 있어야 한다
  # (재생성 시 생성 순서, destroy 시 삭제 순서 보장 — #239)
  depends_on = [module.eks, module.karpenter, aws_vpc_security_group_ingress_rule.eks_api_from_ops]
}

# 접속하는 쪽이 자기 문을 연다: 20-data 의 SG 에 "노드 SG → 5432 / 6379" (Karpenter 노드도 같은 노드 SG)
# 공용 작업 서버(10-network, #232) → EKS private 엔드포인트 443. 서버가 없으면(아직 10-network apply 전) 만들지 않는다
resource "aws_vpc_security_group_ingress_rule" "eks_api_from_ops" {
  count                        = try(local.network.ops_security_group_id, null) == null ? 0 : 1
  security_group_id            = module.eks.cluster_security_group_id
  referenced_security_group_id = local.network.ops_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  description                  = "EKS API from ops workstation (30-cluster, #232)"
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_nodes" {
  security_group_id            = local.data.rds_security_group_id
  referenced_security_group_id = module.eks.node_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "PostgreSQL from EKS nodes (30-cluster)"
}

resource "aws_vpc_security_group_ingress_rule" "redis_from_nodes" {
  security_group_id            = local.data.redis_security_group_id
  referenced_security_group_id = module.eks.node_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  description                  = "Redis from EKS nodes (30-cluster)"
}

# 모니터링 (ADR-0026): Loki·Grafana Pod Identity + Loki Application (버킷 이름에 계정 ID → Git 대신 여기서, #100)
# 나머지 모니터링 Application 은 Git(k8s/argocd/aws-<env>/apps.yaml) — ArgoCD 가 먼저 있어야 한다
module "observability" {
  source           = "../../../modules/aws/observability"
  name             = local.name
  cluster_name     = module.eks.cluster_name
  loki_bucket_name = local.data.loki_bucket_name
  loki_bucket_arn  = local.data.loki_bucket_arn
  git_repo_url     = var.git_repo_url
  tags             = local.tags
  depends_on       = [module.argocd]
}

# EKS 컨트롤 플레인 로그(api·audit·authenticator) → Firehose → 로그 아카이브 (goal #457, #464)
# CloudWatch 로그 그룹은 그대로 두고 사본만 S3 에. 버킷은 20-data 의 module.log_archive
module "eks_logs" {
  source          = "../../../modules/aws/log-firehose"
  name            = "${local.name}-eks-logs"
  bucket_arn      = local.data.log_archive_bucket_arn
  prefix          = "cwlogs/eks/"
  log_group_names = [module.eks.cloudwatch_log_group_name]
  tags            = local.tags
}
