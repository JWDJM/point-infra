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

  # Failover Primary 로 만들 환경 (dr-failover.tf). 꺼져 있으면 없음
  dr_failover_site = var.dr_dns_failover_enabled ? "prod" : null

  # 점검 Failover 한 쌍을 만들 환경 (maintenance.tf, ADR-0030). DR Failover 가 켜져 있고 그 환경 ALB 가 있을 때만
  maintenance_site = (
    var.dr_dns_failover_enabled && var.maintenance_failover_enabled && contains(keys(local.gateway_alb_arns), "prod")
  ) ? "prod" : null

  # 환경 => Gateway ALB ARN. ALB 가 없는 환경은 빠진다
  # 같은 태그의 ALB 가 둘 이상이면 one() 이 실패한다 → 어느 ALB 인지 모르는 채로 레코드를 만들지 않는다
  gateway_alb_arns = {
    for env, lbs in data.aws_lbs.gateway :
    env => one(lbs.arns) if length(lbs.arns) > 0
  }

  # ACM 검증 레코드 (도메인 이름 => 검증 옵션). wildcard(*.alliwant.store)는 apex 와 같은 레코드를 받으므로 apex 것만 만든다
  # 키를 domain_name 으로 둔다: plan 시점에 알 수 있는 값이어야 for_each 가 된다 (레코드 이름은 인증서를 만든 뒤에 정해진다)
  cert_validation_options = {
    for o in aws_acm_certificate.main.domain_validation_options :
    o.domain_name => o if !startswith(o.domain_name, "*.")
  }
}
