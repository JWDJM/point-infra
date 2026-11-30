output "queue_name" {
  description = "중단 알림 SQS 큐 이름 (Helm settings.interruptionQueue)"
  value       = module.karpenter.queue_name
}

output "node_iam_role_name" {
  description = "Karpenter 노드 IAM 역할 이름 (EC2NodeClass.spec.role)"
  value       = module.karpenter.node_iam_role_name
}
