# DR DNS 전환 — ADR-0016 ① (#279)
# Primary(prod 주소 → AWS ALB, aws_route53_record.site["prod"])는 이 헬스체크가 Healthy 일 때만 응답한다.
# 헬스체크는 AWS 가 아니라 GCP 의 공개 깃발 객체를 읽는다 → 내용이 "aws" 면 정상.
# Failover: switch-dns.sh to-gcp 가 깃발을 "gcp" 로 바꿈 → 30초 × 3회 실패 → Secondary(GCP dr-ingress-ip) 응답.
# 사람이 승인한 워크플로만 깃발을 바꾼다 (ADR-0011 승인 기반). ALB 상태로 자동 전환하지 않는다 (evaluate_target_health = false).

resource "aws_route53_health_check" "dr_flag" {
  fqdn              = "storage.googleapis.com"
  port              = 443
  type              = "HTTPS_STR_MATCH"
  resource_path     = var.gcp_dr_dns_flag_path
  search_string     = "aws"
  request_interval  = 30
  failure_threshold = 3
  enable_sni        = true

  tags = { Name = "point-dr-dns-flag" }
}

resource "aws_route53_record" "dr_secondary" {
  #checkov:skip=CKV2_AWS_23:Secondary 는 AWS 밖(GCP DR Global Static IP)을 가리킨다
  count = var.dr_dns_failover_enabled ? 1 : 0

  zone_id        = aws_route53_zone.main.zone_id
  name           = var.domain_name
  type           = "A"
  ttl            = 60
  records        = [var.gcp_dr_ingress_ip]
  set_identifier = "gcp-secondary"

  failover_routing_policy { type = "SECONDARY" }

  # 같은 이름의 단순 레코드가 남아 있으면 Failover 레코드를 만들 수 없다 → prod 레코드 교체가 끝난 뒤 만든다
  depends_on = [aws_route53_record.site]
}
