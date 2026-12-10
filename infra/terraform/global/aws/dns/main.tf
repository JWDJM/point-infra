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

  alias {
    name                   = each.value.dns_name
    zone_id                = each.value.zone_id
    evaluate_target_health = true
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

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# ── DNSSEC 서명 (#330, CKV2_AWS_38) ─────────────────────────────────────────────
# 이 root 는 zone 서명까지만 한다. 체인을 완성하는 DS 레코드는 가비아에 사람이 넣는다 (output dnssec_ds_record)
#   DS 를 넣기 전에는 resolver 가 서명을 검증하지 않으므로 DNS 응답에 영향이 없다
#   ⚠ 서명을 끄거나 KSK·KMS 키를 바꿀 때는 반드시 가비아의 DS 를 먼저 지우고 TTL(최대 48시간)이 지난 뒤에 한다
#     순서를 어기면 검증하는 resolver 에서 도메인 전체(dev·prod)가 응답하지 않는다 (SERVFAIL)
# KSK 용 KMS 키: Route 53 요구 사항 — us-east-1, 비대칭 ECC_NIST_P256, SIGN_VERIFY
#   키 정책은 RDS·Backup 모듈과 같이 jsonencode 로 쓴다 (aws_iam_policy_document 는 Checkov IAM 규칙 오탐)
resource "aws_kms_key" "dnssec" {
  #checkov:skip=CKV_AWS_7:비대칭 키(ECC_NIST_P256)는 KMS 자동 교체를 지원하지 않는다. KSK 교체는 위 순서로 수동
  provider                 = aws.us_east_1
  description              = "Route 53 DNSSEC KSK ${var.domain_name} (#330)"
  customer_master_key_spec = "ECC_NIST_P256"
  key_usage                = "SIGN_VERIFY"
  deletion_window_in_days  = 30

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnableIAMPolicies"
        Effect    = "Allow"
        Principal = { AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "AllowRoute53DNSSECService"
        Effect    = "Allow"
        Principal = { Service = "dnssec-route53.amazonaws.com" }
        Action    = ["kms:DescribeKey", "kms:GetPublicKey", "kms:Sign"]
        Resource  = "*"
        Condition = {
          StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
          ArnLike      = { "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:route53:::hostedzone/*" }
        }
      },
      {
        Sid       = "AllowRoute53DNSSECToCreateGrant"
        Effect    = "Allow"
        Principal = { Service = "dnssec-route53.amazonaws.com" }
        Action    = "kms:CreateGrant"
        Resource  = "*"
        Condition = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
      },
    ]
  })
}

resource "aws_kms_alias" "dnssec" {
  provider      = aws.us_east_1
  name          = "alias/point-route53-dnssec"
  target_key_id = aws_kms_key.dnssec.key_id
}

resource "aws_route53_key_signing_key" "main" {
  hosted_zone_id             = aws_route53_zone.main.zone_id
  key_management_service_arn = aws_kms_key.dnssec.arn
  name                       = "point-ksk"
}

resource "aws_route53_hosted_zone_dnssec" "main" {
  hosted_zone_id = aws_route53_key_signing_key.main.hosted_zone_id
  depends_on     = [aws_route53_key_signing_key.main]
}

# ── 쿼리 로그 (#330, CKV2_AWS_39) ───────────────────────────────────────────────
# public zone 쿼리 로그는 us-east-1 의 CloudWatch Logs 에만 쓸 수 있다. resolver 캐시에 없는 질의만 남는다
resource "aws_cloudwatch_log_group" "dns_query" {
  provider          = aws.us_east_1
  name              = "/aws/route53/${var.domain_name}"
  retention_in_days = var.query_log_retention_days
}

# Route 53 이 로그를 쓰도록 허용. 리전당 10개 한도라 /aws/route53/* 하나로 둔다
resource "aws_cloudwatch_log_resource_policy" "route53_query_log" {
  provider    = aws.us_east_1
  policy_name = "route53-query-logging"
  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "Route53QueryLogs"
      Effect    = "Allow"
      Principal = { Service = "route53.amazonaws.com" }
      Action    = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource  = "arn:${data.aws_partition.current.partition}:logs:us-east-1:${data.aws_caller_identity.current.account_id}:log-group:/aws/route53/*"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:${data.aws_partition.current.partition}:route53:::hostedzone/*" }
      }
    }]
  })
}

resource "aws_route53_query_log" "main" {
  zone_id                  = aws_route53_zone.main.zone_id
  cloudwatch_log_group_arn = aws_cloudwatch_log_group.dns_query.arn
  depends_on               = [aws_cloudwatch_log_resource_policy.route53_query_log]
}
