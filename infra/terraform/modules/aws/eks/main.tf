# EKS 노드 풀 (ADR-0022):
#   system     = 이 모듈의 관리형 노드그룹 (On-Demand, taint CriticalAddonsOnly) — 컨트롤러 전용. Karpenter 자신이 여기 떠야 하므로 MNG
#   general / event / monitoring = Karpenter NodePool (k8s/platform/karpenter) — 앱·이벤트 폭주·모니터링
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

  # 권한: aws-auth ConfigMap 대신 Access Entry. 관리자는 admin_principal_arns 로만 (apply 한 사람이 바뀌어도 권한 유지, #190)
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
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

  # Secret(etcd) 봉투 암호화 — 모듈 기본값과 같지만 코드에 명시한다 (#231)
  #   키 관리자를 안 주면 모듈이 "apply 실행자" 를 넣어, 노트북(IAM 사용자) ↔ 공용 작업 서버(역할)로 바뀔 때마다 키 정책이 바뀐다
  #   → 클러스터 관리자 목록(사람 + 서버 역할)으로 고정. 계정 root 위임 문구(기본 정책)는 유지
  encryption_config      = { resources = ["secrets"] }
  create_kms_key         = true
  kms_key_administrators = var.admin_principal_arns

  enabled_log_types                      = ["api", "audit", "authenticator"]
  cloudwatch_log_group_retention_in_days = var.log_retention_days

  addons = {
    # coredns·metrics-server 는 기본 toleration 에 CriticalAddonsOnly 가 있다 → nodeSelector 만 더해 system 노드에 고정
    coredns = {
      addon_version        = var.addon_versions["coredns"]
      configuration_values = jsonencode({ nodeSelector = { workload = "system" } })
    }
    kube-proxy = { addon_version = var.addon_versions["kube-proxy"] }
    # before_compute: 노드 그룹보다 먼저 설치 → 첫 노드부터 Prefix Delegation·Pod Identity 적용
    vpc-cni = {
      addon_version  = var.addon_versions["vpc-cni"]
      before_compute = true
      # enableNetworkPolicy: 노드 에이전트가 K8s NetworkPolicy 를 집행한다 (#254). 켜도 NetworkPolicy 가 없으면 동작은 그대로
      # nodeAgent.enablePolicyEventLogs: 정책이 막은 연결을 노드 에이전트 로그에 남긴다 — 파드 쪽에서 막혀 VPC Flow Logs 에는 보이지 않는다
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
        nodeAgent           = { enablePolicyEventLogs = "true" }
        env                 = { ENABLE_PREFIX_DELEGATION = "true" }
      })
    }
    eks-pod-identity-agent = { before_compute = true, addon_version = var.addon_versions["eks-pod-identity-agent"] }
    metrics-server = { # HPA(point-query)·KEDA CPU 트리거, kubectl top
      addon_version        = var.addon_versions["metrics-server"]
      configuration_values = jsonencode({ nodeSelector = { workload = "system" } })
    }
    # EBS CSI 드라이버 (#269) — Prometheus·Alertmanager PVC(gp3). 권한은 Pod Identity (pod-identity.tf)
    #   컨트롤러는 system 노드에 고정, 노드 DaemonSet 은 기본값(tolerateAllTaints)으로 monitoring 등 모든 노드에 뜬다
    aws-ebs-csi-driver = {
      addon_version = var.addon_versions["aws-ebs-csi-driver"]
      pod_identity_association = [{
        role_arn        = aws_iam_role.ebs_csi.arn
        service_account = "ebs-csi-controller-sa" # 애드온이 만드는 컨트롤러 SA
      }]
      configuration_values = jsonencode({
        controller = {
          nodeSelector = { workload = "system" }
          tolerations  = [{ key = "CriticalAddonsOnly", operator = "Exists" }]
        }
      })
    }
  }

  eks_managed_node_groups = {
    # 키·이름이 core → system 으로 바뀌어 노드그룹이 새로 만들어진다 (이름 변경은 교체 대상이라 moved 로 막을 수 없다).
    # 이미 core 로 운영 중인 클러스터는 ADR-0022 결과 절 순서로: system 추가 → core drain → core 제거
    system = {
      name           = "${var.name}-ng-system"
      instance_types = var.system_instance_types
      capacity_type  = "ON_DEMAND"
      ami_type       = "AL2023_x86_64_STANDARD"
      min_size       = var.system_min_size
      max_size       = var.system_max_size
      desired_size   = var.system_desired_size # 모듈이 이후 변경을 무시(ignore_changes) → 늘릴 땐 CLI 로 먼저
      labels         = { workload = "system" } # CoreDNS, metrics-server, LBC, ESO, KEDA, Karpenter
      taints = {
        critical = { key = "CriticalAddonsOnly", value = "true", effect = "NO_SCHEDULE" } # 앱 파드는 못 온다
      }
      # 루트 볼륨 암호화 (#231) — 계정 EBS 기본 암호화가 꺼져 있다(공용 계정이라 계정 설정은 바꾸지 않음).
      # Karpenter 노드와 같은 AWS 관리형 키(aws/ebs). 크기·타입은 기존 값 그대로 — 바꾸면 노드가 롤링 교체된다
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 20
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }
    }
  }

  node_security_group_tags = { "karpenter.sh/discovery" = var.cluster_name } # Karpenter 가 이 태그로 노드 SG 를 찾는다
  tags                     = var.tags
}

# ---------------------------------------------------------------
# sg-alb (network-design §4): Gateway ALB 에 붙는 SG. LBC 가 이름으로 찾는다
#   (k8s LoadBalancerConfiguration securityGroups: [point-<env>-alb])
# 80·443 을 허용 CIDR 로 연다. 0.0.0.0/0 은 443 에만 허용 (공통 규칙 §4 예외, 출시 때 prod)
# description 은 바꾸지 않는다 — 바꾸면 SG 가 다시 만들어져 LBC 가 붙인 ALB SG 가 바뀐다
# ---------------------------------------------------------------
locals {
  # 443 허용 CIDR 을 따로 주지 않으면 80 과 같다 (#150)
  alb_https_ingress_cidrs = var.alb_https_ingress_cidrs != null ? var.alb_https_ingress_cidrs : var.alb_ingress_cidrs
}

resource "aws_security_group" "alb" {
  #checkov:skip=CKV2_AWS_5:ALB 는 Terraform 이 아니라 LBC 가 만들고 이 SG 를 붙인다 (k8s/components/aws/gateway.yaml LoadBalancerConfiguration)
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

# Route 53 헬스체크 → ALB 80 (ADR-0030, #508). 80 은 호스트 이름과 관계없이 443 리다이렉트(301)를 돌려주므로
# "ALB 가 응답하는가" 만 본다. 막히면 평소에도 실패로 판정돼 사이트 전체가 점검 페이지로 넘어간다
resource "aws_vpc_security_group_ingress_rule" "alb_http_prefix_list" {
  #checkov:skip=CKV_AWS_260:0.0.0.0/0 이 아니라 AWS 관리형 prefix list(Route 53 헬스체크 대역)만 허용 — Checkov 는 prefix_list_id 를 CIDR 로 보지 못해 공개로 오판한다
  for_each          = toset(var.alb_http_ingress_prefix_list_ids)
  security_group_id = aws_security_group.alb.id
  prefix_list_id    = each.value
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  description       = "HTTP from managed prefix list"
}

# Gateway HTTPS listener (도메인 alliwant.store·ACM, #150)
resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  for_each          = toset(local.alb_https_ingress_cidrs)
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = each.value
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS from allowed CIDR"
}

resource "aws_vpc_security_group_egress_rule" "alb_all" {
  security_group_id = aws_security_group.alb.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "to targets (pod IP)"
}
