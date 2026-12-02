locals {
  tags = {
    project     = "point-platform"
    env         = "shared" # dev·prod 공용
    layer       = "global-dns"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }

  # 환경별 주소와, 그 주소가 가리킬 Gateway ALB 를 찾는 EKS 클러스터 이름
  sites = {
    prod = { hostname = var.domain_name, cluster = "point-prod-eks" }
    dev  = { hostname = "dev.${var.domain_name}", cluster = "point-dev-eks" }
  }

  # 환경 => Gateway ALB ARN. ALB 가 없는 환경은 빠진다
  # 같은 태그의 ALB 가 둘 이상이면 one() 이 실패한다 → 어느 ALB 인지 모르는 채로 레코드를 만들지 않는다
  gateway_alb_arns = {
    for env, lbs in data.aws_lbs.gateway :
    env => one(lbs.arns) if length(lbs.arns) > 0
  }
}
