# modules/aws/karpenter

Karpenter 의 AWS 쪽(terraform-aws-modules/eks//modules/karpenter v21): 컨트롤러 IAM + Pod Identity(kube-system/karpenter), 노드 역할 `KarpenterNodeRole-<cluster>` + Access Entry, 중단 알림 SQS `Karpenter-<cluster>` + EventBridge. Helm·NodePool·EC2NodeClass 는 `k8s/platform/karpenter` (ArgoCD).

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
