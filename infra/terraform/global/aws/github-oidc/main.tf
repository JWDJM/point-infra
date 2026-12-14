# 계정 ID 를 코드에 쓰지 않고 현재 자격 증명에서 조회한다
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# GitHub 이 발급한 OIDC 토큰을 AWS 가 검증하게 한다 (이것만으로는 아무 권한도 없다)
# 같은 URL 의 공급자는 계정에 1개만 만들 수 있다 → 이미 있으면 새로 만들지 않고 import 한다
# GitHub 은 AWS 가 신뢰하는 루트 CA 로 검증하므로 thumbprint_list 를 쓰지 않는다
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"] # 토큰의 aud (configure-aws-credentials 기본값)
}

# 신뢰 정책: 누가 이 역할을 쓸 수 있는가
data "aws_iam_policy_document" "ecr_push_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    # 토큰이 AWS STS 용으로 발급됐는지 확인
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # 레포와 브랜치를 와일드카드 없이 비교 (목록 중 하나와 일치하면 허용)
    # workflow job 에 environment 를 지정하면 sub 가 바뀌므로 이 조건도 바꿔야 한다
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = local.ecr_push_subjects
    }
  }
}

# 권한 정책: 이 역할로 무엇을 할 수 있는가
data "aws_iam_policy_document" "ecr_push" {
  # ECR 로그인 토큰 발급. 저장소 단위로 제한할 수 없어 "*" 를 쓴다
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  # 이미지 push 에 필요한 액션만, 지정한 저장소에만 허용 (삭제·설정 변경 없음)
  # GetDownloadUrlForLayer: 이미 ECR 에 있는 이미지를 AR 로 복사할 때 레이어를 읽는다 (point-backend ci.yml)
  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = local.ecr_repository_arns
  }
}

resource "aws_iam_role" "ecr_push" {
  name               = "gha-ecr-push" # docs/04-infrastructure/security.md 의 역할 이름
  description        = "GitHub Actions ECR push (point-backend, point-frontend main)"
  assume_role_policy = data.aws_iam_policy_document.ecr_push_trust.json
}

resource "aws_iam_role_policy" "ecr_push" {
  name   = "ecr-push"
  role   = aws_iam_role.ecr_push.id
  policy = data.aws_iam_policy_document.ecr_push.json
}

# ---------------------------------------------------------------------------
# point-infra 의 Terraform CI 역할 (#105)
#   gha-terraform-plan  : PR·main 에서 plan 만 (읽기 + state 락)
#   gha-terraform-apply : main 머지 후 environment 승인을 거친 job 만 apply
# 이 root 를 처음 apply 하는 것만 관리자가 로컬에서 1회 한다 (부트스트랩 예외). 이후는 CI 가 apply 한다
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "terraform_plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = local.terraform_plan_subjects
    }
  }
}

resource "aws_iam_role" "terraform_plan" {
  name               = "gha-terraform-plan"
  description        = "GitHub Actions terraform plan (point-infra PR, main)"
  assume_role_policy = data.aws_iam_policy_document.terraform_plan_trust.json
}

# plan 은 모든 리소스를 읽어야 하므로 AWS 관리형 읽기 전용 정책을 쓴다 (쓰기 권한 없음)
resource "aws_iam_role_policy_attachment" "terraform_plan_readonly" {
  role       = aws_iam_role.terraform_plan.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/ReadOnlyAccess"
}

# use_lockfile = true 라서 plan 도 state 옆에 <key>.tflock 을 만들고 지운다. 락 파일에만 쓰기 허용
data "aws_iam_policy_document" "terraform_plan_lock" {
  statement {
    sid       = "StateLockFile"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket_arn}/*.tflock"]
  }
}

resource "aws_iam_role_policy" "terraform_plan_lock" {
  name   = "tfstate-lock"
  role   = aws_iam_role.terraform_plan.id
  policy = data.aws_iam_policy_document.terraform_plan_lock.json
}

data "aws_iam_policy_document" "terraform_apply_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = local.terraform_apply_subjects
    }
  }
}

resource "aws_iam_role" "terraform_apply" {
  name               = "gha-terraform-apply"
  description        = "GitHub Actions terraform apply (point-infra main, environment terraform-apply)"
  assume_role_policy = data.aws_iam_policy_document.terraform_apply_trust.json
  # EKS·RDS 생성이 겹치면 1시간을 넘길 수 있다. workflow 의 role-duration-seconds 와 맞춘다
  max_session_duration = 7200
}

# VPC·EKS·RDS·IAM 역할(IRSA·Pod Identity·Karpenter)까지 만들어야 해서 서비스 단위로 좁히기 어렵다
# 대신 아래 deny 와 environment 승인(main 한정 + 리뷰어)으로 사용 경로를 막는다
resource "aws_iam_role_policy_attachment" "terraform_apply_admin" {
  #checkov:skip=CKV_AWS_274:Terraform apply 역할. 신뢰 조건(environment)·승인·deny 가드레일로 통제 (#105)
  role       = aws_iam_role.terraform_apply.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AdministratorAccess"
}

# 명시적 deny 는 AdministratorAccess 보다 우선한다
data "aws_iam_policy_document" "terraform_apply_guardrails" {
  # 장기 자격 증명(IAM 사용자·Access Key·콘솔 비밀번호)을 만들지 못하게 한다 (security.md: Access Key 0개)
  statement {
    sid    = "DenyLongLivedCredentials"
    effect = "Deny"
    actions = [
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
    ]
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
}

resource "aws_iam_role_policy" "terraform_apply_guardrails" {
  name   = "guardrails"
  role   = aws_iam_role.terraform_apply.id
  policy = data.aws_iam_policy_document.terraform_apply_guardrails.json
}

# --- DR 로그 이관 (.github/workflows/dr-archive-export.yml, #448 PR ③) ---------------------------
# GCS 아카이브를 prod S3 아카이브(envs/aws-prod/20-data/dr-archive.tf)로 옮긴다.
# 쓰기 + 업로드 검증용 읽기만 — 삭제·보존 설정 변경 권한 없음 (Object Lock GOVERNANCE 우회 불가)
data "aws_iam_policy_document" "dr_archive_export_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.terraform_subject_prefix}:environment:dr-archive-export"]
    }
  }
}

resource "aws_iam_role" "dr_archive_export" {
  name               = "gha-dr-archive-export"
  description        = "GitHub Actions dr-archive-export (point-infra, environment dr-archive-export) - DR log archive upload (#448)"
  assume_role_policy = data.aws_iam_policy_document.dr_archive_export_trust.json
}

data "aws_iam_policy_document" "dr_archive_export" {
  statement {
    sid       = "ListArchivePrefixes"
    actions   = ["s3:ListBucket"]
    resources = [local.dr_archive_bucket_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["gcp-logs/*", "manifests/*"]
    }
  }

  statement {
    sid       = "PutAndVerifyObjects"
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${local.dr_archive_bucket_arn}/gcp-logs/*", "${local.dr_archive_bucket_arn}/manifests/*"]
  }
}

resource "aws_iam_role_policy" "dr_archive_export" {
  name   = "dr-archive-upload"
  role   = aws_iam_role.dr_archive_export.id
  policy = data.aws_iam_policy_document.dr_archive_export.json
}

# --- DR Failback 자동화 (.github/workflows/dr-failback.yml, ADR-0031, #543) -------------------------
# 작업 서버(point-prod-ops-terraform)에 SSM Run Command(AWS-RunShellScript)를 보내고 결과를 읽는 것만 허용한다.
# 서버 역할이 관리자 권한이라 "명령 전송 = 서버 권한" 이다 → 신뢰는 dr-production environment(main 한정 + 승인자) 만,
# 대상은 Name 태그가 작업 서버인 인스턴스 1대와 AWS-RunShellScript 문서로 좁힌다. 서버는 같은 커밋의 스크립트만 실행한다
data "aws_iam_policy_document" "dr_failback_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.terraform_subject_prefix}:environment:dr-production"]
    }
  }
}

resource "aws_iam_role" "dr_failback" {
  name               = "gha-dr-failback"
  description        = "GitHub Actions dr-failback (point-infra, environment dr-production) - SSM Run Command to prod ops server only (ADR-0031)"
  assume_role_policy = data.aws_iam_policy_document.dr_failback_trust.json
}

data "aws_iam_policy_document" "dr_failback" {
  # 작업 서버를 Name 태그로 찾는다 (Describe 는 리소스 단위로 제한할 수 없다)
  statement {
    sid       = "FindOpsServer"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }

  # 명령 전송: 인스턴스는 작업 서버 태그만
  statement {
    sid       = "SendToOpsServer"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${data.aws_partition.current.partition}:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:resourceTag/Name"
      values   = [local.dr_failback_ops_server_name]
    }
  }

  # 명령 전송: 문서는 AWS-RunShellScript 만
  statement {
    sid       = "RunShellScriptOnly"
    actions   = ["ssm:SendCommand"]
    resources = ["arn:${data.aws_partition.current.partition}:ssm:${var.region}::document/AWS-RunShellScript"]
  }

  # 결과 읽기 (리소스 단위 제한 불가)
  statement {
    sid       = "ReadCommandResult"
    actions   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "dr_failback" {
  name   = "dr-failback-ssm"
  role   = aws_iam_role.dr_failback.id
  policy = data.aws_iam_policy_document.dr_failback.json
}
