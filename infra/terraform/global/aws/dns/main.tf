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
  #checkov:skip=CKV2_AWS_23:LBC 가 만든 Gateway ALB(data.aws_lb)를 가리키는 alias — Checkov 는 Terraform 밖 리소스를 모른다
  for_each = data.aws_lb.gateway
  zone_id  = aws_route53_zone.main.zone_id
  name     = local.sites[each.key].hostname
  type     = "A"

  # prod 는 dr_dns_failover_enabled 일 때 Failover Primary (dr-failover.tf, ADR-0016 ①, #279)
  set_identifier  = local.dr_failover_site == each.key ? "aws-primary" : null
  health_check_id = local.dr_failover_site == each.key ? aws_route53_health_check.dr_flag.id : null

  dynamic "failover_routing_policy" {
    for_each = local.dr_failover_site == each.key ? [1] : []
    content { type = "PRIMARY" }
  }

  # 점검 페이지가 켜져 있으면 ALB 대신 점검 Failover 한 쌍(maintenance.tf)을 가리킨다 — ALB 무응답이면 점검 페이지 (ADR-0030)
  alias {
    name    = local.maintenance_site == each.key ? aws_route53_record.origin_alb[each.key].fqdn : each.value.dns_name
    zone_id = local.maintenance_site == each.key ? aws_route53_zone.main.zone_id : each.value.zone_id
    # Failover Primary 는 깃발 헬스체크로만 판단한다 — ALB 상태로 자동 전환하지 않는다 (ADR-0011)
    evaluate_target_health = local.dr_failover_site != each.key
  }
}

# HTTPS 인증서 하나로 dev·prod 를 함께 쓴다: alliwant.store + *.alliwant.store (dev.alliwant.store 포함)
# ALB 와 같은 리전(ap-northeast-2). ARN 을 Git 에 쓰지 않는다 — LBC 가 Gateway listener hostname 으로 찾아 붙인다 (ADR-0014)
resource "aws_acm_certificate" "main" {
  domain_name               = var.domain_name
  subject_alternative_names = ["*.${var.domain_name}"]
  validation_method         = "DNS"

  # 교체할 때 새 인증서를 먼저 만든다 (ALB listener 가 쓰는 인증서는 지울 수 없다)
  lifecycle { create_before_destroy = true }
}

# DNS 검증 레코드. 갱신 때도 ACM 이 다시 확인하므로 지우지 않는다
resource "aws_route53_record" "cert_validation" {
  for_each = local.cert_validation_options
  zone_id  = aws_route53_zone.main.zone_id
  name     = each.value.resource_record_name
  type     = each.value.resource_record_type
  records  = [each.value.resource_record_value]
  ttl      = 300
}

# GCP DR Certificate Manager DNS 인증(#282) 갱신 때도 확인하므로 지우지 않는다.
resource "aws_route53_record" "gcp_dr_cert_validation" {
  zone_id = aws_route53_zone.main.zone_id
  name    = var.gcp_dr_cert_dns_auth.name
  records = [var.gcp_dr_cert_dns_auth.data]
  type    = "CNAME"
  ttl     = 300
}

# 발급(ISSUED)까지 기다린다. NS 가 가비아에 위임된 뒤에만 끝난다
resource "aws_acm_certificate_validation" "main" {
  certificate_arn         = aws_acm_certificate.main.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}
