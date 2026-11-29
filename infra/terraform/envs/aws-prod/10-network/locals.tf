locals {
  env          = "prod"
  name         = "point-${local.env}"
  cluster_name = "point-${local.env}-eks" # 서브넷·노드 SG 태그, k8s/platform 값과 같아야 한다
  tags = {
    project     = "point-platform"
    env         = local.env
    layer       = "10-network"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }
}
