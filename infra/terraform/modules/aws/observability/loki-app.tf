# Loki ArgoCD Application — Git(k8s/argocd/aws-<env>/apps.yaml)이 아니라 여기서 만든다.
# 버킷 이름에 계정 ID 가 들어가 Public 레포에 쓸 수 없다 → helm parameters 로 bucketNames 만 덮어쓴다 (#100, modules/aws/argocd-bootstrap 의 apps_app 과 같은 방식)
# 나머지 설정은 Git 의 k8s/platform/monitoring/loki/values.yaml
locals {
  loki_app_name = "loki"
}

resource "helm_release" "loki_app" {
  name       = "${var.name}-loki-app"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = var.argocd_apps_chart_version
  namespace  = "argocd"
  values = [yamlencode({
    applications = {
      (local.loki_app_name) = {
        namespace = "argocd"
        project   = "default"
        sources = [
          {
            repoURL        = "https://grafana.github.io/helm-charts"
            chart          = "loki"
            targetRevision = var.loki_chart_version
            helm = {
              releaseName = "loki"
              valueFiles  = ["$values/k8s/platform/monitoring/loki/values.yaml"]
              parameters = concat([
                { name = "loki.storage.bucketNames.chunks", value = var.loki_bucket_name },
                { name = "loki.storage.bucketNames.ruler", value = var.loki_bucket_name },
                { name = "loki.storage.bucketNames.admin", value = var.loki_bucket_name },
              ], var.loki_extra_helm_parameters)
            }
          },
          { repoURL = var.git_repo_url, targetRevision = var.git_revision, ref = "values" },
        ]
        destination = { server = "https://kubernetes.default.svc", namespace = var.namespace }
        syncPolicy = {
          automated   = { prune = true, selfHeal = true }
          syncOptions = ["CreateNamespace=true"]
          # ServiceMonitor CRD(kube-prometheus-stack)가 아직 없으면 실패한다 → 뜰 때까지 다시 시도
          retry = {
            limit   = 10
            backoff = { duration = "30s", factor = 2, maxDuration = "5m" }
          }
        }
      }
    }
  })]
  depends_on = [aws_eks_pod_identity_association.loki]
}
