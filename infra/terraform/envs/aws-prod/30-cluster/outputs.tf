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

output "argocd_root_application_name" {
  description = "ArgoCD root Application 이름 (kubectl -n argocd get application <이름>)"
  value       = module.argocd.root_application_name
}

output "argocd_apps_application_name" {
  description = "앱 Application 이름 — 이미지 주소(ECR)를 Terraform 이 넣는다 (#100)"
  value       = module.argocd.apps_application_name
}

output "argocd_admin_password_command" {
  description = "ArgoCD 초기 admin 비밀번호 확인 명령"
  value       = "kubectl -n ${module.argocd.argocd_namespace} get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
}

output "loki_role_arn" {
  description = "Loki Pod Identity 역할 ARN (monitoring/loki)"
  value       = module.observability.loki_role_arn
}

output "grafana_role_arn" {
  description = "Grafana Pod Identity 역할 ARN (monitoring/grafana, CloudWatch 읽기)"
  value       = module.observability.grafana_role_arn
}

output "loki_application_name" {
  description = "Loki Application 이름 — 버킷 이름을 Terraform 이 넣는다 (#100)"
  value       = module.observability.loki_application_name
}

output "eks_logs_delivery_stream_arn" {
  description = "EKS 컨트롤 플레인 로그 → S3 Firehose 전달 스트림 ARN (#464)"
  value       = module.eks_logs.delivery_stream_arn
}
