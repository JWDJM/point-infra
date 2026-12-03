variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "state_bucket" {
  description = "bootstrap/aws 가 만든 state 버킷 (아래 계층 output 을 읽을 때)"
  type        = string
}

variable "api_allowed_cidrs" {
  description = "EKS API public 엔드포인트 허용 CIDR (팀원 공인 IP /32)"
  type        = list(string)
}

variable "alb_ingress_cidrs" {
  description = "Gateway ALB HTTP 허용 CIDR (network-design §4)"
  type        = list(string)
}

variable "alb_https_ingress_cidrs" {
  description = "Gateway ALB HTTPS(443) 허용 CIDR. 넣지 않으면 alb_ingress_cidrs 와 같다 (#150)"
  type        = list(string)
  default     = null
}

variable "admin_principal_arns" {
  description = "클러스터 관리자 Access Entry IAM ARN (apply 하는 본인 포함 전원, #190)"
  type        = list(string)
  default     = []
}

variable "git_repo_url" {
  description = "ArgoCD 가 감시하는 GitOps 리포 — k8s/argocd/*/apps.yaml 의 repoURL 과 같은 값"
  type        = string
  default     = "https://github.com/JWDJM/point-infra.git"
}
