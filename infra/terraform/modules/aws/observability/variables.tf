variable "name" {
  description = "리소스 이름 접두사 (point-<env>). IAM 역할 = <name>-loki, <name>-grafana"
  type        = string
}

variable "cluster_name" {
  description = "Pod Identity 를 연결할 EKS 클러스터 이름"
  type        = string
}

variable "loki_bucket_name" {
  description = "Loki 버킷 이름 (20-data output). Loki Application 의 bucketNames 로 넣는다"
  type        = string
}

variable "loki_bucket_arn" {
  description = "Loki 버킷 ARN (20-data output). Loki 역할은 이 버킷만 읽고 쓴다"
  type        = string
}

variable "namespace" {
  description = "모니터링 네임스페이스 (k8s/argocd/aws-<env>/apps.yaml 의 destination 과 같게)"
  type        = string
  default     = "monitoring"
}

variable "loki_service_account" {
  description = "Loki 서비스계정 이름 — k8s/platform/monitoring/loki/values.yaml serviceAccount.name 과 같아야 한다"
  type        = string
  default     = "loki"
}

variable "grafana_service_account" {
  description = "Grafana 서비스계정 이름 — k8s/platform/monitoring/kube-prometheus-stack/values.yaml grafana.serviceAccount.name 과 같아야 한다"
  type        = string
  default     = "grafana"
}

variable "git_repo_url" {
  description = "Loki Application 이 values 파일을 읽는 GitOps 리포"
  type        = string
}

variable "git_revision" {
  description = "values 파일을 읽을 브랜치"
  type        = string
  default     = "main"
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm 차트 버전 (Application 생성용, modules/aws/argocd-bootstrap 과 같게)"
  type        = string
  default     = "2.0.10"
}

variable "loki_chart_version" {
  description = "grafana/loki Helm 차트 버전"
  type        = string
  default     = "7.7.0"
}

variable "loki_extra_helm_parameters" {
  description = "Loki Application 에 더할 helm parameters (환경 차이만 — 예: dev 노드 배치, ADR-0028). 기본은 없음"
  type = list(object({
    name  = string
    value = string
  }))
  default = []
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}
