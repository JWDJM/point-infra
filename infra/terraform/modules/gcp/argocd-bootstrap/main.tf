# GKE에 ArgoCD 설치 + root Application(App of Apps) + 앱 Application 을 만든다.
# 이후 플랫폼 워크로드는 Git(k8s/argocd/gcp-dr/)이, 앱 매니페스트는 Git(k8s/overlays/gcp-dr/)이 채운다. (ADR-0009)
resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true
}

resource "helm_release" "root_app" {
  depends_on = [helm_release.argocd]
  name       = "root-gcp-dr"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"

  values = [yamlencode({
    applications = {
      root-gcp-dr = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.git_repo_url
          targetRevision = "main"
          path           = "k8s/argocd/gcp-dr"
        }
        destination = { server = "https://kubernetes.default.svc", namespace = "argocd" }
        syncPolicy  = { automated = { prune = true, selfHeal = true } }
      }
    }
  })]
}

# 앱 Application(apps-gcp-dr)은 Git 이 아니라 여기서 만든다 (#122, AWS modules/aws/argocd-bootstrap #100 과 같은 방식).
# overlays/gcp-dr 의 이미지 주소는 PROJECT_ID 자리표시자다 — Public 레포라 프로젝트 ID 를 커밋할 수 없다.
# kustomize.images 로 주소만 덮어쓰고, 태그(newTag)는 Git(promote 의 bump PR) 값을 그대로 쓴다.
# overlay 에 직접 덮어쓰면 같은 이름 항목이 바뀌며 newTag 가 지워지므로, 래퍼(overlays/gcp-dr-ar)를 본다.
resource "helm_release" "apps_app" {
  depends_on = [helm_release.argocd]
  name       = "apps-gcp-dr"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"

  values = [yamlencode({
    applications = {
      apps-gcp-dr = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.git_repo_url
          targetRevision = "main"
          path           = "k8s/overlays/gcp-dr-ar"
          kustomize = {
            images = [for name in var.app_images : "${var.image_placeholder_registry}/${name}=${var.image_registry}/${name}"]
          }
        }
        destination = { server = "https://kubernetes.default.svc", namespace = "point" }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["CreateNamespace=true"]
          # db-migration Job(Sync hook)이 실패하면 sync 를 다시 시도한다 — DR 은 Cloud SQL 승격 후 자동으로 이어진다 (ADR-0024)
          retry = {
            limit   = 10
            backoff = { duration = "30s", factor = 2, maxDuration = "5m" }
          }
        }
      }
    }
  })]
}
