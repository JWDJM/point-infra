# EKS 에 ArgoCD 설치 + root Application(App of Apps) + 앱 Application 을 만든다.
# 이후 Karpenter·LBC·ESO·KEDA 는 Git(k8s/argocd/aws-<env>/)이, 앱 매니페스트는 Git(k8s/overlays/aws-<env>/)이 채운다 (ADR-0009)

locals {
  root_app_name = "root-aws-${var.env}"
  apps_app_name = "apps-aws-${var.env}"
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
    # UI 를 앱 Gateway(ALB)의 /argocd 경로로 노출 (#206). 라우트는 k8s/platform/argocd (Application argocd-route)
    # - server.insecure: ALB 가 TLS 를 끝내고 파드에는 HTTP 로 보낸다. false 면 서버가 HTTP 요청을 HTTPS 로 리다이렉트해 ALB 경유 접속이 안 된다
    # - server.rootpath: 서버가 /argocd 접두어를 스스로 떼고 처리한다 (/healthz 는 루트에도 남아 차트 probe 그대로).
    #   rootpath 가 있으면 basehref 도 같은 값이 된다 (argo-cd v3.6.3 cmd/argocd-server) — 경고 로그가 없도록 같은 값으로 둔다
    configs = {
      params = {
        "server.insecure" = true
        "server.rootpath" = "/argocd"
        "server.basehref" = "/argocd"
      }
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

# 앱 Application(apps-aws-<env>)은 Git 이 아니라 여기서 만든다 (#100).
# overlays/aws-<env> 의 이미지 주소는 ACCOUNT_ID 자리표시자다 — Public 레포라 계정 ID 를 커밋할 수 없다.
# kustomize.images 로 주소만 덮어쓰고, 태그(newTag)는 Git(CI 봇 커밋) 값을 그대로 쓴다.
# ArgoCD 는 `kustomize edit set image <이름>=<주소>` 를 path 의 kustomization 에 실행한다. overlay 에 직접 하면 같은 이름 항목이
# 바뀌며 newTag 가 지워지므로, overlay 를 감싼 래퍼(overlays/aws-<env>-ecr)를 보고 overlay 가 만든 자리표시자 주소를 바꾼다.
resource "helm_release" "apps_app" {
  depends_on = [helm_release.argocd]
  name       = local.apps_app_name
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"

  values = [yamlencode({
    applications = {
      (local.apps_app_name) = {
        namespace = "argocd"
        project   = "default"
        source = {
          repoURL        = var.git_repo_url
          targetRevision = var.git_revision
          path           = "k8s/overlays/aws-${var.env}-ecr"
          kustomize = {
            images = [for name in var.app_images : "${var.image_placeholder_registry}/${name}=${var.image_registry}/${name}"]
          }
        }
        destination = { server = "https://kubernetes.default.svc", namespace = "point" }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["CreateNamespace=true"]
          # db-migration Job(Sync hook)이 실패하면 sync 를 다시 시도한다 — 새 클러스터에서는 Karpenter·ESO 가 준비될 때까지 재시도한다 (ADR-0024)
          retry = {
            limit   = 10
            backoff = { duration = "30s", factor = 2, maxDuration = "5m" }
          }
        }
      }
    }
  })]
}
