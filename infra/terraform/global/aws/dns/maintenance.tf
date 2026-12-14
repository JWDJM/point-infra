# 점검 안내 페이지 자동 표시 — ADR-0030 ③ (#508)
# 주소 결정 순서:
#   1. 깃발(GCS dr-flag)이 aws 가 아니면 → GCP 서비스 (dr-failover.tf, 지금과 같다. 사람이 승인한 워크플로만 바꾼다)
#   2. 아니면 ALB 가 응답하는가 (아래 헬스체크) → AWS 서비스
#   3. ALB 무응답 → 점검 페이지 (GCP GCS + 상시 HTTPS 로드밸런서, gcp-dr-standby maintenance-page.tf)
# 구현: prod Primary(site["prod"]) 가 ALB 대신 아래 이름(origin)의 Failover 한 쌍을 alias 로 가리킨다.
# 점검 페이지로 넘어가도 화면만 바뀌고 데이터는 그대로다 → 자동. DB 승격이 걸린 GCP 전환만 사람이 정한다 (ADR-0011 유지)

# ALB 80 을 ALB 주소로 확인한다. 80 은 호스트 이름과 관계없이 443 리다이렉트(301)를 돌려주고, Route 53 은 3xx 를 정상으로 본다.
# 443 은 listener hostname(alliwant.store)으로 묶여 ALB 주소로는 맞는 응답이 오지 않는다.
# 주소(alliwant.store)로 확인하지 않는다 — 점검 페이지로 넘어간 뒤에는 점검 페이지를 확인하게 되어 정상/실패가 계속 뒤집힌다.
# 선행: ALB 보안그룹 80 에 Route 53 헬스체크 대역 허용 — GLOBAL 15.177.0.0/18 이 실제 요청 출발지 (#525·#527·#529). 빠지면 평소에도 실패 → 사이트 전체가 점검 페이지
resource "aws_route53_health_check" "alb" {
  for_each = local.maintenance_site == null ? {} : { (local.maintenance_site) = data.aws_lb.gateway[local.maintenance_site] }

  fqdn              = each.value.dns_name
  port              = 80
  type              = "HTTP"
  resource_path     = "/"
  request_interval  = 30
  failure_threshold = 3
  # 확인 지점을 3개 리전(최소값)으로 묶는다 — ALB SG 80 에 이 리전 대역만 허용했다 (30-cluster alb_http_healthcheck_cidrs, #527)
  regions = ["ap-northeast-1", "ap-southeast-1", "ap-southeast-2"]

  tags = { Name = "point-${each.key}-alb" }
}

resource "aws_route53_record" "origin_alb" {
  #checkov:skip=CKV2_AWS_23:LBC 가 만든 Gateway ALB(data.aws_lb)를 가리키는 alias — Checkov 는 Terraform 밖 리소스를 모른다
  for_each = aws_route53_health_check.alb

  zone_id         = aws_route53_zone.main.zone_id
  name            = "origin.${var.domain_name}"
  type            = "A"
  set_identifier  = "alb-primary"
  health_check_id = each.value.id

  failover_routing_policy { type = "PRIMARY" }

  alias {
    name                   = data.aws_lb.gateway[each.key].dns_name
    zone_id                = data.aws_lb.gateway[each.key].zone_id
    evaluate_target_health = false # 위 헬스체크로만 판단한다
  }
}

resource "aws_route53_record" "origin_maintenance" {
  #checkov:skip=CKV2_AWS_23:Secondary 는 AWS 밖(GCP 점검 페이지 Global Static IP)을 가리킨다
  for_each = aws_route53_health_check.alb

  zone_id        = aws_route53_zone.main.zone_id
  name           = "origin.${var.domain_name}"
  type           = "A"
  ttl            = 60
  records        = [var.gcp_dr_maintenance_ip]
  set_identifier = "maintenance-secondary"

  failover_routing_policy { type = "SECONDARY" }
}
