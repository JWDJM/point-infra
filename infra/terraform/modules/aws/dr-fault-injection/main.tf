# DR 리전 장애 주입 (#438) — AWS FIS 로 prod VPC 의 모든 서브넷(public·app·data) 출입 트래픽을 차단한다
#   재현: 사용자 접속 불가(ALB) · 앱 다운(EKS 노드) · GCP→RDS 복제 중단(data) → 실제 장애 조건에서 RTO·RPO 실측
#   동작: FIS 가 서브넷 NACL 을 복제해 deny 규칙을 넣어 붙이고, duration 이 끝나면 원래 NACL 로 되돌린다
#   이 모듈은 "템플릿"만 만든다 (비용 없음). 실험 시작·중지는 사람만 (AGENTS §4.1, #442)
#   ⚠️ 작업 서버(ops-workstation)도 app 서브넷에 있어 실험 중에는 접속이 끊길 수 있다 → 중지는 콘솔 또는 aws fis stop-experiment

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  # FIS 는 target 하나에 resource_arns 를 5개까지만 받는다 → 계층(public·app·data)별 target 으로 나눈다
  subnet_arns = {
    for tier, ids in var.subnet_groups : tier => [
      for id in ids :
      "arn:${data.aws_partition.current.partition}:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:subnet/${id}"
    ]
  }
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["fis.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

# 실험 역할 — FIS 가 NACL 을 복제·교체·삭제할 때 쓴다
resource "aws_iam_role" "this" {
  name               = "${var.name}-fis-region-outage"
  description        = "AWS FIS experiment role - subnet connectivity disruption for DR drill (#438)" # IAM 설명은 ASCII 만
  assume_role_policy = data.aws_iam_policy_document.trust.json
  tags               = var.tags
}

# AWS 관리형 정책 (FIS 공식 튜토리얼 "Simulate a connectivity event" 가 쓰는 정책)
#   NACL 생성·삭제를 FIS 가 만든 것(managedByFIS 태그)으로 제한하는 조건이 정책 안에 들어 있다
resource "aws_iam_role_policy_attachment" "network" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSFaultInjectionSimulatorNetworkAccess"
}

resource "aws_fis_experiment_template" "region_outage" {
  description = "DR drill: block all traffic in/out of every ${var.name} subnet for ${var.duration} (#438)"
  role_arn    = aws_iam_role.this.arn

  # 계층마다 같은 차단 액션을 동시에 시작한다 (start_after 없음 = 병렬)
  dynamic "action" {
    for_each = local.subnet_arns
    content {
      name        = "disrupt-${action.key}-subnets"
      action_id   = "aws:network:disrupt-connectivity"
      description = "scope=all: deny all traffic entering and leaving ${action.key} subnets (intra-subnet allowed)"

      parameter {
        key   = "scope"
        value = "all"
      }
      parameter {
        key   = "duration"
        value = var.duration
      }

      target {
        key   = "Subnets"
        value = "${action.key}-subnets"
      }
    }
  }

  dynamic "target" {
    for_each = local.subnet_arns
    content {
      name           = "${target.key}-subnets"
      resource_type  = "aws:ec2:subnet"
      selection_mode = "ALL"
      resource_arns  = target.value
    }
  }

  # 자동 중지 조건 없음 — 사람이 상황을 보며 콘솔·CLI 로 중지한다. 끝나면 FIS 가 NACL 을 되돌린다
  stop_condition {
    source = "none"
  }

  experiment_options {
    empty_target_resolution_mode = "fail" # 서브넷이 하나라도 안 잡히면 시작하지 않는다
  }

  tags = merge(var.tags, { Name = "${var.name}-fis-region-outage" })
}
