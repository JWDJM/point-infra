# Route 53 public hosted zone (dev·prod 공용)
resource "aws_route53_zone" "main" {
  name    = var.domain_name
  comment = "point-platform dev·prod (#150)"

  # zone 이 다시 만들어지면 NS 4개가 바뀌어, 가비아에 다시 넣기 전까지 도메인이 끊긴다
  lifecycle { prevent_destroy = true }
}

# 환경별 Gateway ALB. Terraform 이 아니라 AWS Load Balancer Controller 가 Gateway point/point 로 만든다 (ADR-0014)
# 태그로 찾으므로 ALB 가 없으면(예: dev 30-cluster destroy) 빈 목록 → 그 환경 레코드만 만들지 않는다
data "aws_lbs" "gateway" {
  for_each = local.sites
  tags = {
    "elbv2.k8s.aws/cluster"     = each.value.cluster
    "gateway.k8s.aws.alb/stack" = "point/point"
  }
}

data "aws_lb" "gateway" {
  for_each = local.gateway_alb_arns
  arn      = each.value
}

# 주소 → ALB. ALB 가 다시 만들어지면(DNS 이름이 바뀜) 이 root 를 다시 apply 해야 갱신된다
resource "aws_route53_record" "site" {
  for_each = data.aws_lb.gateway
  zone_id  = aws_route53_zone.main.zone_id
  name     = local.sites[each.key].hostname
  type     = "A"

  alias {
    name                   = each.value.dns_name
    zone_id                = each.value.zone_id
    evaluate_target_health = true
  }
}
