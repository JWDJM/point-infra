# 운영자·k8s 설정이 쓰는 값

output "cluster_name" {
  description = "EKS 클러스터 이름"
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "EKS API 주소"
  value       = module.eks.cluster_endpoint
}

output "kubeconfig_command" {
  description = "kubeconfig 등록 명령"
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "alb_security_group_id" {
  description = "sg-alb"
  value       = module.eks.alb_security_group_id
}

output "karpenter_queue_name" {
  description = "Karpenter 중단 알림 큐 (Helm settings.interruptionQueue)"
  value       = module.karpenter.queue_name
}

output "karpenter_node_role_name" {
  description = "Karpenter 노드 역할 (EC2NodeClass.spec.role)"
  value       = module.karpenter.node_iam_role_name
}
