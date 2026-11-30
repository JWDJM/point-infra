# EKS 에 ArgoCD 설치 + root Application(App of Apps) 1개만 만든다.
# 이후 Karpenter·LBC·ESO·KEDA·앱은 Git(k8s/argocd/aws-<env>/)이 채운다 (ADR-0009)

locals {
  root_app_name = "root-aws-${var.env}"
}

resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true

  # 설치 시점에는 system 노드그룹(taint CriticalAddonsOnly)만 있다 — 앱 노드는 ArgoCD 가 설치할 Karpenter 가 만든다.
  # ArgoCD 도 컨트롤러이므로 system 노드에 고정한다 (ADR-0022)
  values = [yamlencode({
    global = {
      additionalLabels = var.labels
      nodeSelector     = { workload = "system" }
      tolerations = [{
        key      = "CriticalAddonsOnly"
        operator = "Exists"
        effect   = "NoSchedule"
      }]
    }
  })]
}

resource "helm_release" "root_app" {
  depends_on = [helm_release.argocd]
  name       = local.root_app_name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"

  values = [yamlencode({
    applications = {
      (local.root_app_name) = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.git_repo_url
          targetRevision = var.git_revision
          path           = "k8s/argocd/aws-${var.env}"
        }
        destination = { server = "https://kubernetes.default.svc", namespace = "argocd" }
        syncPolicy  = { automated = { prune = true, selfHeal = true } }
      }
    }
  })]
}
