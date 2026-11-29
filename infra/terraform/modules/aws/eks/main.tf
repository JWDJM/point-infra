# EKS: core(user-service·point-command·point-query, ADR-0024) = Managed NodeGroup On-Demand / event = Karpenter Spot (modules/aws/karpenter)
# 클러스터 안의 컨트롤러(LBC, ESO, KEDA, Karpenter Helm)와 NodePool 은 ArgoCD 가 설치한다 (ADR-0009). 여기서는 AWS 쪽 권한까지만.
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0" # v21: 변수 이름 변경 (cluster_name → name 등), AWS provider >= 6 필요

  name               = var.cluster_name
  kubernetes_version = var.cluster_version

  vpc_id     = var.vpc_id
  subnet_ids = var.subnet_ids # Private-App 3개 (노드 + 컨트롤 플레인 ENI)

  # API 서버: public 은 허용 CIDR 만, 노드는 private 엔드포인트로
  endpoint_public_access       = true
  endpoint_private_access      = true
  endpoint_public_access_cidrs = var.api_allowed_cidrs

  # 권한: aws-auth ConfigMap 대신 Access Entry. apply 한 주체는 자동 관리자
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true
  access_entries = {
    for arn in var.admin_principal_arns : arn => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  enabled_log_types                      = ["api", "audit", "authenticator"]
  cloudwatch_log_group_retention_in_days = var.log_retention_days

  addons = {
    coredns    = {}
    kube-proxy = {}
    # before_compute: 노드 그룹보다 먼저 설치 → 첫 노드부터 Prefix Delegation·Pod Identity 적용
    vpc-cni = {
      before_compute       = true
      configuration_values = jsonencode({ env = { ENABLE_PREFIX_DELEGATION = "true" } })
    }
    eks-pod-identity-agent = { before_compute = true }
    metrics-server         = {} # HPA(point-query)·KEDA CPU 트리거, kubectl top
  }

  eks_managed_node_groups = {
    core = {
      name           = "${var.name}-ng-core"
      instance_types = var.core_instance_types
      capacity_type  = "ON_DEMAND"
      ami_type       = "AL2023_x86_64_STANDARD"
      min_size       = var.core_min_size
      max_size       = var.core_max_size
      desired_size   = var.core_desired_size # 모듈이 이후 변경을 무시(ignore_changes) → 늘릴 땐 CLI 로 먼저
      labels         = { workload = "core" }
    }
  }

  node_security_group_tags = { "karpenter.sh/discovery" = var.cluster_name } # Karpenter 가 이 태그로 노드 SG 를 찾는다
  tags                     = var.tags
}

# ---------------------------------------------------------------
# sg-alb (network-design §4): Gateway ALB 에 붙는 SG. LBC 가 이름으로 찾는다
#   (k8s LoadBalancerConfiguration securityGroups: [point-<env>-alb])
# 도메인·ACM 확보 전이라 80 만 연다. 0.0.0.0/0 은 넣지 않는다 (공통 규칙 §4)
# ---------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${var.name}-alb"
  description = "Gateway ALB - HTTP from allowed CIDRs"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-alb" })
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  for_each          = toset(var.alb_ingress_cidrs)
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  description       = "HTTP from allowed CIDR"
}

resource "aws_vpc_security_group_egress_rule" "alb_all" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "to targets (pod IP)"
}
