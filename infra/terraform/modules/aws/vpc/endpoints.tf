# AWS 사설 경로 + 엔드포인트 정책 (#256, #198 3단계)
# 목적: 탈취됐을 때 유출로 이어지는 경로(자격 증명·시크릿·이미지·S3)를 PrivateLink 로 옮기고, 엔드포인트 정책으로 우리 계정만 허용한다.
#   - Interface: 호출하는 주체(principal)가 우리 계정일 때만 — 공격자 계정 자격 증명으로 우리 VPC 안에서 호출하는 것을 막는다
#   - S3 Gateway: 대상 버킷이 우리 계정일 때만 + AWS 관리 버킷 읽기 — 공격자 버킷으로 올리는 것을 막는다
# 한계: 정책은 이 리전 엔드포인트를 타는 호출에만 걸린다. 다른 리전 주소로 NAT 를 거치는 우회는 DNS Firewall(#255)이 막는다
# NAT 는 유지한다 (GitHub·외부 레지스트리, 엔드포인트가 없는 서비스 — #198)
data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id

  # 유출 위험이 큰 경로만 (#256 범위). logs·monitoring·elasticloadbalancing·ec2·sqs·ssm 계열은 NAT 유지 (#300)
  interface_endpoints = var.enable_private_endpoints ? toset(["sts", "eks-auth", "secretsmanager", "ecr.api", "ecr.dkr"]) : toset([])

  # 엔드포인트 ENI 를 둘 App 서브넷 — dev 는 1개(비용), prod 는 AZ 마다. 1개여도 VPC 전체가 쓴다 (다른 AZ 에서는 AZ 간 트래픽)
  endpoint_subnet_ids = slice(module.vpc.private_subnets, 0, var.interface_endpoint_subnet_count)
}

resource "aws_security_group" "endpoints" {
  count       = var.enable_private_endpoints ? 1 : 0
  name        = "${var.name}-vpce"
  description = "Interface VPC endpoints - HTTPS from VPC"
  vpc_id      = module.vpc.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-vpce" })
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_https" {
  count             = var.enable_private_endpoints ? 1 : 0
  security_group_id = aws_security_group.endpoints[0].id
  description       = "HTTPS from VPC"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.cidr
}

# Interface 엔드포인트 정책: 우리 계정 principal 만.
#   aws:ResourceAccount 는 쓰지 않는다 — ecr:GetAuthorizationToken 처럼 리소스가 없는 호출이 막히고,
#   EKS 애드온 이미지(vpc-cni·coredns 등)는 AWS 소유 ECR 계정에 있어 우리 노드가 받아야 한다
data "aws_iam_policy_document" "interface_endpoint" {
  #checkov:skip=CKV_AWS_1:엔드포인트 정책 — 모든 액션을 aws:PrincipalAccount(우리 계정) 조건으로 제한한다 (#256)
  #checkov:skip=CKV_AWS_49:위와 같음 — 액션이 아니라 호출 주체 계정으로 제한하는 정책
  statement {
    sid       = "OnlyOurAccountPrincipals"
    actions   = ["*"]
    resources = ["*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:PrincipalAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_vpc_endpoint" "interface" {
  for_each = local.interface_endpoints

  vpc_id              = module.vpc.vpc_id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = local.endpoint_subnet_ids
  security_group_ids  = [aws_security_group.endpoints[0].id]
  private_dns_enabled = true # 기존 SDK·CLI 호출이 주소를 바꾸지 않고 엔드포인트를 탄다 (VPC enable_dns_hostnames·support 필요)
  policy              = data.aws_iam_policy_document.interface_endpoint.json
  tags                = merge(var.tags, { Name = "${var.name}-${replace(each.key, ".", "-")}" })
}

# S3 Gateway 엔드포인트 정책: 우리 계정 버킷 + AWS 관리 버킷 읽기만
#   AWS 관리 버킷 이름은 공식 문서 기준 — 바뀌면 이미지 pull·패키지 설치가 실패한다 (dev 에서 노드 교체까지 확인, #256)
data "aws_iam_policy_document" "s3_endpoint" {
  #checkov:skip=CKV_AWS_1:엔드포인트 정책 — 우리 계정 버킷(aws:ResourceAccount) + AWS 관리 버킷 읽기만 (#256)
  #checkov:skip=CKV_AWS_49:위와 같음 — 액션이 아니라 대상 버킷 계정으로 제한하는 정책
  statement {
    sid       = "OurAccountBuckets"
    actions   = ["*"]
    resources = ["*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceAccount"
      values   = [local.account_id]
    }
  }

  statement {
    sid     = "AwsManagedBucketsRead"
    actions = ["s3:GetObject"]
    resources = [
      "arn:aws:s3:::prod-${var.region}-starport-layer-bucket/*", # ECR 이미지 레이어 (우리 ECR·AWS 소유 ECR 모두)
      "arn:aws:s3:::al2023-repos-${var.region}-de612dc2/*",      # AL2023 패키지 저장소 (노드·공용 작업 서버 dnf)
      "arn:aws:s3:::amazon-ssm-${var.region}/*",                 # SSM Agent 업데이트 (공용 작업 서버)
      "arn:aws:s3:::aws-ssm-${var.region}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}
