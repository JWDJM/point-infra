# ---------------------------------------------------------------
# Pod Identity: 컨트롤러 ServiceAccount = IAM 역할 (ArgoCD 가 설치하는 차트의 SA 이름과 같아야 한다)
#   - kube-system/aws-load-balancer-controller : ALB·대상 그룹 (공식 정책, LBC v3.6.3)
#   - external-secrets/external-secrets        : Secrets Manager 의 정해진 ARN 만 읽기
# Karpenter 는 modules/aws/karpenter
# ---------------------------------------------------------------
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# --- AWS Load Balancer Controller ---
resource "aws_iam_policy" "aws_lbc" {
  name   = "${var.name}-aws-lbc"
  policy = file("${path.module}/policies/aws-lbc-iam-policy.json")
  tags   = var.tags
}

resource "aws_iam_role" "aws_lbc" {
  name               = "${var.name}-aws-lbc"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "aws_lbc" {
  role       = aws_iam_role.aws_lbc.name
  policy_arn = aws_iam_policy.aws_lbc.arn
}

resource "aws_eks_pod_identity_association" "aws_lbc" {
  cluster_name    = module.eks.cluster_name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.aws_lbc.arn
  tags            = var.tags
}

# --- External Secrets Operator ---
# 와일드카드(point-<env>/*, rds!db-*) 대신 정확한 ARN 만 → 다른 환경·다른 DB 의 비밀을 읽지 못한다
data "aws_iam_policy_document" "eso" {
  statement {
    sid       = "ReadAppSecrets"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = var.eso_secret_arns
  }
}

resource "aws_iam_policy" "eso" {
  name   = "${var.name}-external-secrets"
  policy = data.aws_iam_policy_document.eso.json
  tags   = var.tags
}

resource "aws_iam_role" "eso" {
  name               = "${var.name}-external-secrets"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "eso" {
  role       = aws_iam_role.eso.name
  policy_arn = aws_iam_policy.eso.arn
}

resource "aws_eks_pod_identity_association" "eso" {
  cluster_name    = module.eks.cluster_name
  namespace       = "external-secrets"
  service_account = "external-secrets" # Helm 차트 기본 SA
  role_arn        = aws_iam_role.eso.arn
  tags            = var.tags
}
