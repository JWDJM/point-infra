# 팀 공용 Terraform 작업 서버 (#232) — 30-cluster plan·apply 를 개인 노트북이 아닌 이 서버에서 한다
#   30-cluster 의 helm_release(ArgoCD)는 plan 부터 EKS API 에 접속한다. CI runner 는 허용 IP 밖이라 못 하고(#116),
#   이 서버는 VPC 안에서 EKS private 엔드포인트로 접속한다 (클러스터 SG 443 허용은 30-cluster 가 연다)
# 접속: SSM Session Manager 만 (SSH·Public IP 없음). 누가 접속했는지는 CloudTrail StartSession 에 남는다
# 권한: 서버 역할 하나 (CI apply 역할과 같은 AdministratorAccess + 같은 가드레일) — 접속할 수 있는 사람 = apply 할 수 있는 사람

data "aws_partition" "current" {}

# AL2023 최신 AMI. 바뀌어도 서버를 다시 만들지 않는다 (lifecycle ignore_changes)
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  state_bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${var.state_bucket}"
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name                 = "${var.name}-ops-terraform"
  description          = "Shared Terraform workstation via SSM Session Manager (#232)" # IAM 설명은 ASCII 만
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# CI 의 gha-terraform-apply 와 같은 권한 (global/aws/github-oidc). EKS·IAM·VPC 를 모두 만들어야 해서 서비스 단위로 좁히기 어렵다
resource "aws_iam_role_policy_attachment" "admin" {
  #checkov:skip=CKV_AWS_274:Terraform 작업 서버 역할. SSM 접속 권한 + 아래 deny 가드레일로 통제 (#232)
  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AdministratorAccess"
}

# 명시적 deny 는 AdministratorAccess 보다 우선한다 — CI apply 역할의 가드레일과 같고, 자기 권한을 고치는 것도 막는다
data "aws_iam_policy_document" "guardrails" {
  # 장기 자격 증명(IAM 사용자·Access Key·콘솔 비밀번호)을 만들지 못하게 한다 (security.md: Access Key 0개)
  statement {
    sid       = "DenyLongLivedCredentials"
    effect    = "Deny"
    actions   = ["iam:CreateUser", "iam:CreateAccessKey", "iam:CreateLoginProfile", "iam:UpdateLoginProfile"]
    resources = ["*"]
  }

  # state 버킷 삭제·버전 관리 해제·이전 버전 삭제를 막는다 (state 복구 수단 보호)
  statement {
    sid    = "ProtectStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
      "s3:DeleteObjectVersion",
    ]
    resources = [local.state_bucket_arn, "${local.state_bucket_arn}/*"]
  }

  # 서버 안에서 이 역할의 권한·신뢰 관계를 바꾸지 못하게 한다 (바꾸려면 Git → CI apply)
  statement {
    sid    = "ProtectSelf"
    effect = "Deny"
    actions = [
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:UpdateAssumeRolePolicy",
      "iam:DeleteRole",
    ]
    resources = [aws_iam_role.this.arn]
  }
}

resource "aws_iam_role_policy" "guardrails" {
  name   = "guardrails"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.guardrails.json
}

resource "aws_iam_instance_profile" "this" {
  name = "${var.name}-ops-terraform"
  role = aws_iam_role.this.name
  tags = var.tags
}

# 들어오는 규칙 없음 (SSM 은 서버가 밖으로 연결한다). 나가는 것은 HTTPS 만:
#   SSM·AWS API·EKS private 엔드포인트·GitHub·HashiCorp/Helm/K8s 배포본·dnf 저장소 (DNS 는 VPC 리졸버라 SG 와 무관)
resource "aws_security_group" "this" {
  name        = "${var.name}-ops-terraform"
  description = "Ops Terraform workstation - no inbound, HTTPS outbound only (#232)"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-ops-terraform" })
}

resource "aws_vpc_security_group_egress_rule" "https" {
  #checkov:skip=CKV_AWS_382:나가는 HTTPS 는 AWS API·GitHub·배포본 다운로드에 필요 (들어오는 규칙 없음)
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS out (SSM, AWS API, EKS private endpoint, GitHub, tool downloads)"
}

resource "aws_instance" "this" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [aws_security_group.this.id]
  iam_instance_profile        = aws_iam_instance_profile.this.name
  associate_public_ip_address = false
  monitoring                  = false

  metadata_options {
    http_tokens                 = "required" # IMDSv2 만
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_size
    encrypted   = true # 계정 EBS 기본 암호화가 꺼져 있다 (#231) — 명시
  }

  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    terraform_version = var.terraform_version
    kubectl_version   = var.kubectl_version
    helm_version      = var.helm_version
    region            = var.region
    env               = var.env
    state_bucket      = var.state_bucket
    git_repo_url      = var.git_repo_url
  })
  user_data_replace_on_change = true # 도구 버전을 바꾸면 서버를 새로 만든다 (상태 없는 서버)

  tags = merge(var.tags, { Name = "${var.name}-ops-terraform" })

  lifecycle {
    ignore_changes = [ami] # 새 AMI 가 나올 때마다 교체하지 않는다. 갱신은 서버를 taint 해서
  }
}
