variable "git_repo_url" {
  description = "ArgoCD 가 감시하는 GitOps 리포"
  type        = string
}

variable "argocd_chart_version" {
  description = "argo-cd Helm 차트 버전 (https://argoproj.github.io/argo-helm)"
  type        = string
  default     = "7.6.12"
}

variable "argocd_apps_chart_version" {
  description = "argocd-apps Helm 차트 버전 (root·앱 Application 생성용, AWS argocd-bootstrap 과 같은 값)"
  type        = string
  default     = "2.0.10"
}

variable "image_registry" {
  description = "앱 이미지 레지스트리 주소 (asia-northeast3-docker.pkg.dev/<프로젝트 ID>/point-apps) — 호출하는 쪽이 project_id 로 만든다. 코드·Git 에 프로젝트 ID 를 쓰지 않는다 (#122)"
  type        = string
}

variable "image_placeholder_registry" {
  description = "overlays/gcp-dr images 의 newName 에 쓴 자리표시자 레지스트리 — 래퍼가 이 주소를 image_registry 로 바꾼다"
  type        = string
  default     = "asia-northeast3-docker.pkg.dev/PROJECT_ID/point-apps"
}

variable "app_images" {
  description = "kustomize.images 로 주소를 덮어쓸 이미지 이름 (overlays/gcp-dr images 의 name 과 같아야 한다. event-service 없음, ADR-0004)"
  type        = list(string)
  default     = ["db-migration", "user-service", "point-command", "point-query", "web"]
}
