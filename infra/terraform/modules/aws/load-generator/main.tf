# 부하 발생기 (#375) — k6 를 AWS 안에서 돌려 prod ALB 에 5천~2만 RPS 를 만든다 (#372)
#   PC 한 대는 약 2,000 RPS 가 한계였다 (2026-12-10: VU 2000 소진, dropped_iterations 6,142)
# 접속: SSM Session Manager 만 (SSH·Public IP·인바운드 없음). 작업 서버(ops-workstation, #232)와 같은 방식
# 권한: SSM 접속용만 — AWS 리소스를 바꿀 권한이 없다 (작업 서버와 다른 점)
# 나가는 경로: Private-App → NAT → ALB. ALB 가 보는 출발 IP 는 NAT EIP → alb_ingress_cidrs 에 사람이 추가한다 (terraform-guide)

data "aws_partition" "current" {}

# AL2023 최신 AMI. 바뀌어도 다시 만들지 않는다 (lifecycle ignore_changes)
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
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

# role · SG · instance profile 은 instance_count 가 0 이어도 남긴다 (비용 없음, 켜고 끌 때 IAM 변경이 없게)
resource "aws_iam_role" "this" {
  name                 = "${var.name}-load-generator"
  description          = "k6 load generator via SSM Session Manager (#375)" # IAM 설명은 ASCII 만
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
  tags                 = var.tags
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "this" {
  name = "${var.name}-load-generator"
  role = aws_iam_role.this.name
  tags = var.tags
}

# 인바운드 없음. 나가는 것은 HTTPS 만: ALB(NAT 경유) · SSM · GitHub(k6 배포본 · 레포)
resource "aws_security_group" "this" {
  name        = "${var.name}-load-generator"
  description = "k6 load generator - no inbound, HTTPS outbound only (#375)"
  vpc_id      = var.vpc_id
  tags        = merge(var.tags, { Name = "${var.name}-load-generator" })
}

resource "aws_vpc_security_group_egress_rule" "https" {
  #checkov:skip=CKV_AWS_382:부하 대상 ALB(공인 DNS) · SSM · GitHub 로 나가는 HTTPS (인바운드 없음)
  security_group_id = aws_security_group.this.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  description       = "HTTPS out (ALB via NAT, SSM, GitHub)"
}

resource "aws_instance" "this" {
  count = var.instance_count

  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_ids[count.index % length(var.subnet_ids)] # AZ 에 번갈아 → NAT EIP 도 나뉜다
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
    k6_version   = var.k6_version
    region       = var.region
    git_repo_url = var.git_repo_url
  })
  user_data_replace_on_change = true # 도구 버전을 바꾸면 새로 만든다 (상태 없는 서버)

  tags = merge(var.tags, { Name = "${var.name}-load-generator-${count.index + 1}" })

  lifecycle {
    ignore_changes = [ami] # 새 AMI 가 나올 때마다 교체하지 않는다
  }
}
