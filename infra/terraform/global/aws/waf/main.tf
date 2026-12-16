# 환경별 Gateway ALB. Terraform 이 아니라 AWS Load Balancer Controller 가 Gateway point/point 로 만든다 (ADR-0014)
# global/aws/dns 와 같은 태그로 찾는다. ALB 가 없으면(예: dev 30-cluster destroy) 빈 목록 → 연결만 건너뛴다
data "aws_lbs" "gateway" {
  for_each = local.environments
  tags = {
    "elbv2.k8s.aws/cluster"     = each.value.cluster
    "gateway.k8s.aws.alb/stack" = "point/point"
  }

  # 태그가 바뀌거나 조회가 비면 연결이 조용히 삭제된다 → require_alb 환경은 여기서 멈춘다
  lifecycle {
    postcondition {
      condition     = !each.value.require_alb || length(self.arns) > 0
      error_message = "${each.key} Gateway ALB 를 태그로 찾지 못함 — WAF 연결이 지워지지 않게 중단. ALB 가 생긴 뒤 다시 실행"
    }
  }
}

module "waf" {
  source   = "../../../modules/aws/waf"
  for_each = local.environments

  name               = "point-${each.key}"
  alb_arn            = lookup(local.gateway_alb_arns, each.key, null)
  rule_actions       = each.value.rule_actions
  rate_limit         = each.value.rate_limit
  rate_limit_auth    = each.value.rate_limit_auth
  log_retention_days = each.value.log_retention_days
  tags               = { env = each.key }
}
