variable "env" {
  description = "환경 이름 (dev, prod) — root Application 이 k8s/argocd/aws-<env> 를 본다"
  type        = string
}

variable "git_repo_url" {
  description = "ArgoCD 가 감시하는 GitOps 리포 (k8s/argocd/aws-<env>/apps.yaml 의 repoURL 과 같아야 한다)"
  type        = string
}

variable "git_revision" {
  description = "root Application 이 따라가는 브랜치"
  type        = string
  default     = "main"
}

variable "argocd_chart_version" {
  description = "argo-cd Helm 차트 버전 (https://argoproj.github.io/argo-helm)"
  type        = string
  default     = "10.20.0"
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm 차트 버전 (root Application 생성용)"
  type        = string
  default     = "2.0.10"
}

variable "labels" {
  description = "ArgoCD 리소스에 붙일 공통 라벨 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}

variable "image_registry" {
  description = "앱 이미지 레지스트리 주소 (<계정ID>.dkr.ecr.<리전>.amazonaws.com) — 호출하는 쪽이 aws_caller_identity 로 만든다. 코드·Git 에 계정 ID 를 쓰지 않는다 (#100)"
  type        = string
}

variable "image_placeholder_registry" {
  description = "overlays/aws-<env> images 의 newName 에 쓴 자리표시자 레지스트리 — 래퍼가 이 주소를 image_registry 로 바꾼다"
  type        = string
  default     = "ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com"
}

variable "app_images" {
  description = "kustomize.images 로 주소를 덮어쓸 이미지 이름 (overlays/aws-<env> images 의 name 과 같아야 한다)"
  type        = list(string)
  default     = ["db-migration", "user-service", "point-command", "point-query", "event-service", "web"]
}
