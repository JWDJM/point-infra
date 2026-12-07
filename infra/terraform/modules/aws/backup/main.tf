# AWS Backup — 장기 보관 스냅샷·백업 정책 (#236)
#   RDS 자체 자동 백업(PITR, prod 7일)은 그대로 두고, 그보다 긴 보관·한곳 관리를 AWS Backup 이 맡는다
#   대상은 태그로 고른다. 공용 계정이라 selection_tags 를 모두 만족하는 리소스만 (다른 사용처의 같은 태그 제외)
#   주의: RDS 스냅샷은 vault 키가 아니라 RDS 자체 KMS 키로 암호화된다 — vault 키는 독립 암호화를 지원하는 리소스용

data "aws_partition" "current" {}

resource "aws_kms_key" "this" {
  description             = "AWS Backup vault ${var.name} (#236)"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  tags                    = var.tags
}

resource "aws_kms_alias" "this" {
  name          = "alias/${var.name}-backup"
  target_key_id = aws_kms_key.this.key_id
}

resource "aws_backup_vault" "this" {
  name        = "${var.name}-backup-vault"
  kms_key_arn = aws_kms_key.this.arn
  tags        = var.tags
}

resource "aws_backup_plan" "this" {
  name = "${var.name}-backup-plan"

  rule {
    rule_name         = "daily"
    target_vault_name = aws_backup_vault.this.name
    schedule          = var.schedule # 기본 02:00 KST — RDS 자동 백업 창(00:22 KST)과 겹치지 않게
    start_window      = 60           # 분
    completion_window = 240          # 분

    lifecycle {
      delete_after = var.retention_days
    }

    recovery_point_tags = var.tags
  }

  # 월간 — 매월 1일 시점을 1년 보관 (금융권 감사: 월말 시점 재현). 일간과 같은 날엔 복구 지점이 2개 생긴다
  rule {
    rule_name         = "monthly"
    target_vault_name = aws_backup_vault.this.name
    schedule          = var.monthly_schedule
    start_window      = 60
    completion_window = 240

    lifecycle {
      delete_after = var.monthly_retention_days
    }

    recovery_point_tags = merge(var.tags, { BackupRule = "monthly" })
  }

  tags = var.tags
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["backup.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name               = "${var.name}-backup"
  description        = "AWS Backup service role (#236)"
  assume_role_policy = data.aws_iam_policy_document.trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

resource "aws_iam_role_policy_attachment" "restore" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForRestores"
}

# 리소스 종류(ARN 패턴) AND 모든 selection_tags 를 만족하는 것만
resource "aws_backup_selection" "this" {
  name         = "${var.name}-tagged"
  plan_id      = aws_backup_plan.this.id
  iam_role_arn = aws_iam_role.this.arn
  resources    = var.resource_arn_patterns

  condition {
    dynamic "string_equals" {
      for_each = var.selection_tags
      content {
        key   = "aws:ResourceTag/${string_equals.key}"
        value = string_equals.value
      }
    }
  }
}
