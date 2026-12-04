# 환경별 Gateway ALB. Terraform 이 아니라 AWS Load Balancer Controller 가 Gateway point/point 로 만든다 (ADR-0014)
# global/aws/dns 와 같은 태그로 찾는다. ALB 가 없으면(예: dev 30-cluster destroy) 빈 목록 → 연결만 건너뛴다
data "aws_lbs" "gateway" {
  for_each = local.environments
  tags = {
    "elbv2.k8s.aws/cluster"     = each.value.cluster
    "gateway.k8s.aws.alb/stack" = "point/point"
  }
}

module "waf" {
  source   = "../../../modules/aws/waf"
  for_each = local.environments

  name               = "point-${each.key}"
  alb_arn            = lookup(local.gateway_alb_arns, each.key, null)
  count_only         = each.value.count_only
  rate_limit         = each.value.rate_limit
  log_retention_days = each.value.log_retention_days
  tags               = { env = each.key }
}
