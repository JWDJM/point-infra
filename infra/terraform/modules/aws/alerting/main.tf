# AWS 알림 → SNS → Slack (#355) — Amazon Q Developer in chat applications(구 AWS Chatbot)
#   AWS 가 직접 내는 알림(CloudWatch 알람, AWS Budgets, AWS Backup 등)을 이 토픽 하나로 모아 Slack 채널에 보낸다
#   k8s 안의 Prometheus 알람은 Alertmanager → Slack 웹훅으로 따로 간다 (#200). Lambda 로 웹훅을 부르지 않는다 (AGENTS §2 Decision Lock, ADR-0002)
#   알람 규칙 자체는 이 모듈 밖에서 만들고 alarm_actions 에 topic_arn 을 넣는다 (#140 RDS, #199 Budgets 등)

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  # 이 토픽에 publish 하는 AWS 서비스. AWS 관리형 키(aws/sns)는 키 정책을 바꿀 수 없어 CloudWatch 알람이 publish 하지 못한다 → 고객 관리형 키
  publisher_services = [
    "cloudwatch.amazonaws.com", # CloudWatch 알람
    "budgets.amazonaws.com",    # AWS Budgets (#199)
    "backup.amazonaws.com",     # AWS Backup 작업 알림
    "events.amazonaws.com",     # EventBridge 규칙 (AWS Health 등, #303)
  ]
  slack_enabled = var.slack_team_id != "" && var.slack_channel_id != ""
}

# ── 암호화 키 ───────────────────────────────────────────────────────────────
data "aws_iam_policy_document" "kms" {
  #checkov:skip=CKV_AWS_109:키 정책의 Resource "*" 는 이 키 자신이다. AccountAdmin 은 AWS 기본 키 정책 문장 (계정 IAM 으로 관리 위임)
  #checkov:skip=CKV_AWS_111:위와 같음 — 서비스 문장은 aws:SourceAccount 로 같은 계정만 허용
  #checkov:skip=CKV_AWS_356:키 정책에서는 Resource 가 "*" 만 가능하다 (붙어 있는 키 하나를 뜻함)
  # 계정 관리자(IAM 정책)가 키를 관리할 수 있게 하는 기본 문장
  statement {
    sid       = "AccountAdmin"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${local.account_id}:root"]
    }
  }

  # publish 하는 서비스가 메시지를 암호화할 수 있게 한다. 같은 계정에서 온 요청만
  statement {
    sid       = "AllowPublisherServices"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = local.publisher_services
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_kms_key" "this" {
  description             = "SNS alerts topic ${var.name}"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.kms.json
  tags                    = var.tags
}

resource "aws_kms_alias" "this" {
  name          = "alias/${var.name}-alerts"
  target_key_id = aws_kms_key.this.key_id
}

# ── SNS 토픽 ────────────────────────────────────────────────────────────────
resource "aws_sns_topic" "this" {
  name              = "${var.name}-alerts"
  kms_master_key_id = aws_kms_key.this.arn
  tags              = var.tags
}

data "aws_iam_policy_document" "topic" {
  # 계정 안의 IAM 주체(CLI 테스트 publish 등)
  statement {
    sid       = "AccountOwner"
    actions   = ["sns:Publish", "sns:Subscribe", "sns:GetTopicAttributes", "sns:ListSubscriptionsByTopic"]
    resources = [aws_sns_topic.this.arn]
    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid       = "AllowPublisherServices"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.this.arn]
    principals {
      type        = "Service"
      identifiers = local.publisher_services
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "this" {
  arn    = aws_sns_topic.this.arn
  policy = data.aws_iam_policy_document.topic.json
}

# ── Slack 채널 연결 (Amazon Q Developer in chat applications) ──────────────
#   Slack 워크스페이스 승인(OAuth)은 콘솔에서 사람이 1회 한다 → 그 뒤 slack_team_id·slack_channel_id 가 들어오면 만든다
#   값이 비어 있으면 토픽만 만든다 (plan 이 깨지지 않게)

# 채널이 쓰는 역할: 알림 카드에 알람 그래프·상세를 그릴 때 CloudWatch 읽기만 (없으면 알람 알림이 표시되지 않는다)
resource "aws_iam_role" "chatbot" {
  count = local.slack_enabled ? 1 : 0
  name  = "${var.name}-alerts-chatbot"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "chatbot.amazonaws.com" }
      Action    = "sts:AssumeRole"
      # aws:SourceAccount 조건을 두지 않는다 — 두었을 때 테스트 메시지는 오지만 CloudWatch 알람 알림은 Slack 에 표시되지 않았다 (#355, 2026-12-09)
      #   알람 카드는 이 역할로 알람·지표를 읽어 그린다. 역할 권한은 CloudWatch 읽기만이라 위험이 작다
    }]
  })
  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "chatbot" {
  count      = local.slack_enabled ? 1 : 0
  role       = aws_iam_role.chatbot[0].name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/CloudWatchReadOnlyAccess"
}

resource "aws_chatbot_slack_channel_configuration" "this" {
  count = local.slack_enabled ? 1 : 0

  # 설정(control plane) API 는 us-east-2·us-west-2·ap-southeast-1·eu-west-1 에만 있다. 토픽은 다른 리전(서울)이어도 된다
  region = var.chatbot_region

  configuration_name = "${var.name}-alerts"
  iam_role_arn       = aws_iam_role.chatbot[0].arn
  slack_team_id      = var.slack_team_id
  slack_channel_id   = var.slack_channel_id
  sns_topic_arns     = [aws_sns_topic.this.arn]
  logging_level      = var.chatbot_logging_level # 기본 ERROR. 알림이 안 올 때 INFO 로 올려 받은 이벤트를 본다 (#355)

  # 지정하지 않으면 AdministratorAccess 가 기본 가드레일 → Slack 에서 관리자 권한 명령이 가능해진다. 읽기 전용으로 막는다
  guardrail_policy_arns       = ["arn:${data.aws_partition.current.partition}:iam::aws:policy/CloudWatchReadOnlyAccess"]
  user_authorization_required = false

  tags = var.tags
}
