# ---------------------------------------------------------------
# Pod Identity: 컨트롤러 ServiceAccount = IAM 역할 (ArgoCD 가 설치하는 차트의 SA 이름과 같아야 한다)
#   - kube-system/aws-load-balancer-controller : ALB·대상 그룹 (공식 정책, LBC v3.6.3)
#   - external-secrets/external-secrets        : Secrets Manager 의 정해진 ARN 만 읽기
#   - kube-system/ebs-csi-controller-sa        : EBS 볼륨 생성·연결 (AWS 관리형 정책, 애드온 pod_identity_association 으로 연결)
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

# --- EBS CSI 드라이버 (#269) ---
# 연결(association)은 main.tf 의 aws-ebs-csi-driver 애드온 pod_identity_association 이 만든다 (별도 리소스를 두면 중복)
# 볼륨 암호화는 StorageClass(encrypted, AWS 관리형 키 aws/ebs)로 — 관리형 키라 KMS 권한 추가가 필요 없다
resource "aws_iam_role" "ebs_csi" {
  name               = "${var.name}-ebs-csi"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}
