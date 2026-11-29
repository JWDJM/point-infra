# Karpenter 의 AWS 쪽: 컨트롤러 IAM(Pod Identity), 노드 IAM 역할 + Access Entry, SQS Interruption Queue, EventBridge 규칙
# Helm 차트와 NodePool/EC2NodeClass 는 클러스터 안 리소스라 ArgoCD 가 설치한다 (ADR-0009, k8s/platform/karpenter, k8s/argocd)
# 중단 알림 큐는 앱 메시지 큐가 아니다 — Spot 회수 예고(2분 전)를 받아 미리 파드를 옮긴다 (앱은 Redis Stream, ADR-0019)
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 21.0"

  cluster_name = var.cluster_name

  # 노드 역할 이름 고정 → EC2NodeClass.spec.role 에 그대로 적는다 (KarpenterNodeRole-point-<env>-eks)
  node_iam_role_use_name_prefix = false
  node_iam_role_name            = "KarpenterNodeRole-${var.cluster_name}"
  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" # Session Manager 접속
  }

  # 큐 이름 고정 → Helm values settings.interruptionQueue 에 그대로 적는다 (Karpenter-point-<env>-eks)
  queue_name = "Karpenter-${var.cluster_name}"

  # 기본값: namespace kube-system, service_account karpenter
  create_pod_identity_association = true

  # 컨트롤러 정책이 관리형 정책 크기 한도(6,144자)를 넘어 apply 실패 (LimitExceeded) → 인라인 정책(10,240자)
  enable_inline_policy = true

  tags = var.tags
}
