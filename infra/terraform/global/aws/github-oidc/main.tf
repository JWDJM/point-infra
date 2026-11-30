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
  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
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
