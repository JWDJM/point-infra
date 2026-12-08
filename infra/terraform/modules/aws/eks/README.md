# modules/aws/eks

EKS(terraform-aws-modules/eks v21), Access Entry, 애드온(vpc-cni Prefix Delegation·pod-identity-agent before_compute, coredns, kube-proxy, metrics-server, aws-ebs-csi-driver), system 관리형 노드그룹(taint `CriticalAddonsOnly`, 컨트롤러 전용 — ADR-0022), sg-alb(`point-<env>-alb`, 허용 CIDR 80), Pod Identity(LBC 공식 정책 / ESO 정확한 비밀 ARN / EBS CSI AWS 관리형 정책). 컨트롤러 Helm 은 ArgoCD (ADR-0009).

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
