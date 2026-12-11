# Route 53 Resolver DNS Firewall + 쿼리 로그 (#255, #198 2단계 — egress 통제)
# VPC 안의 모든 것(노드·컨트롤러·NetworkPolicy 밖 파드·작업 서버)이 허용 목록에 있는 도메인으로만 이름을 풀게 한다.
#   1. allowed 목록 → ALLOW
#   2. 나머지 전부("*") → dns_firewall_mode 에 따라 ALERT(기록만) 또는 BLOCK(NODATA 응답)
# 순서: dev ALERT → 쿼리 로그로 빠진 도메인 보충 → dev BLOCK → prod (WAF #398 과 같은 방식)
# 한계: 이름 풀이만 막는다. IP 를 직접 쓰거나 VPC Resolver 를 안 쓰는(외부 DNS 직접 질의) 통신은 못 막는다 — NetworkPolicy(#254)·SG 로 보완

locals {
  dns_firewall_enabled = var.dns_firewall_mode != "off"

  # 허용 목록 시작점 — "*.x" 는 x 의 하위 도메인만 맞는다 → 최상위도 따로 적는다
  dns_firewall_base_domains = [
    # AWS 서비스(엔드포인트·EKS·ECR·S3·STS·SSM·RDS·ElastiCache 등), VPC 내부 이름
    "amazonaws.com", "*.amazonaws.com", "*.aws",
    "time.aws.com", # 노드 NTP (chrony) — dev ALERT 로그에서 확인 (#255)
    "*.compute.internal", "*.ec2.internal",
    "*.cluster.local", # 노드 resolv.conf search 확장이 VPC Resolver 로 새는 경우
    # GitHub (ArgoCD 저장소, Helm 차트 github.io, ghcr 이미지 blob)
    "github.com", "*.github.com", "*.githubusercontent.com", "*.github.io", "ghcr.io", "*.ghcr.io",
    # 컨테이너 이미지 레지스트리
    "quay.io", "*.quay.io", "docker.io", "*.docker.io", "*.docker.com",
    "public.ecr.aws", "*.public.ecr.aws", "registry.k8s.io", "*.pkg.dev",
    # ECR Public 이미지 레이어 — public.ecr.aws 가 HTTP 리다이렉트로 이 CloudFront 배포에서 내려준다 (DNS CNAME 이 아니라 위 리다이렉트 신뢰가 안 닿는다).
    #   *.cloudfront.net 전체는 열지 않는다 (임의 배포로 나가는 길이 된다). 2026-12-11 노드 교체 때 Karpenter·LBC ImagePullBackOff
    "d5l0dvt14r5h8.cloudfront.net",
    # ArgoCD 차트의 redis 이미지 주소 (ecr-public.aws.com/docker/library/redis) — "*.aws" 는 aws.com 을 덮지 않는다
    "ecr-public.aws.com",
    # Helm 저장소 (github.io 외)
    "charts.external-secrets.io", "get.helm.sh",
    # 작업 서버 도구 (terraform·kubectl 설치)
    "releases.hashicorp.com", "registry.terraform.io", "dl.k8s.io",
    # 알림 (Alertmanager → Slack, prod)
    "hooks.slack.com",
  ]
}

resource "aws_cloudwatch_log_group" "dns_query" {
  count             = local.dns_firewall_enabled ? 1 : 0
  name              = "/aws/route53resolver/${var.name}/query-logs"
  retention_in_days = var.dns_query_log_retention_days
  tags              = var.tags
}

# 모든 DNS 질의를 기록한다 (firewall_rule_action 필드로 ALERT·BLOCK 을 구분)
resource "aws_route53_resolver_query_log_config" "this" {
  count           = local.dns_firewall_enabled ? 1 : 0
  name            = "${var.name}-dns-query"
  destination_arn = aws_cloudwatch_log_group.dns_query[0].arn
  tags            = var.tags
}

resource "aws_route53_resolver_query_log_config_association" "this" {
  count                        = local.dns_firewall_enabled ? 1 : 0
  resolver_query_log_config_id = aws_route53_resolver_query_log_config.this[0].id
  resource_id                  = module.vpc.vpc_id
}

resource "aws_route53_resolver_firewall_domain_list" "allowed" {
  count = local.dns_firewall_enabled ? 1 : 0
  name  = "${var.name}-dns-allowed"
  # AWS 는 도메인 끝에 "." 을 붙여 저장한다 → 코드도 맞춰야 plan 이 매번 변경으로 나오지 않는다 (#255)
  domains = distinct([for d in concat(local.dns_firewall_base_domains, var.dns_firewall_extra_domains) : endswith(d, ".") ? d : "${d}."])
  tags    = var.tags
}

resource "aws_route53_resolver_firewall_domain_list" "all" {
  count   = local.dns_firewall_enabled ? 1 : 0
  name    = "${var.name}-dns-all"
  domains = ["*."] # AWS 저장 형식 (끝 ".")
  tags    = var.tags
}

resource "aws_route53_resolver_firewall_rule_group" "this" {
  count = local.dns_firewall_enabled ? 1 : 0
  name  = "${var.name}-dns-firewall"
  tags  = var.tags
}

resource "aws_route53_resolver_firewall_rule" "allow" {
  count                   = local.dns_firewall_enabled ? 1 : 0
  name                    = "allow-listed"
  action                  = "ALLOW"
  firewall_domain_list_id = aws_route53_resolver_firewall_domain_list.allowed[0].id
  firewall_rule_group_id  = aws_route53_resolver_firewall_rule_group.this[0].id
  priority                = 100

  # 허용한 이름에서 시작한 CNAME 대상(CDN: cloudfront.net·edgesuite.net·googleusercontent.com 등)은 다시 검사하지 않는다.
  # 기본값(INSPECT)이면 quay·docker·pkg.dev 가 CDN 주소로 이어져 나머지 규칙에 걸린다 — dev ALERT 로그에서 확인 (#255).
  # CDN 도메인을 목록에 직접 넣으면 *.cloudfront.net 처럼 남의 배포까지 열리므로 이 방식을 쓴다
  firewall_domain_redirection_action = "TRUST_REDIRECTION_DOMAIN"
}

resource "aws_route53_resolver_firewall_rule" "others" {
  count                   = local.dns_firewall_enabled ? 1 : 0
  name                    = "others"
  action                  = upper(var.dns_firewall_mode) # ALERT | BLOCK
  block_response          = var.dns_firewall_mode == "block" ? "NODATA" : null
  firewall_domain_list_id = aws_route53_resolver_firewall_domain_list.all[0].id
  firewall_rule_group_id  = aws_route53_resolver_firewall_rule_group.this[0].id
  priority                = 200
}

resource "aws_route53_resolver_firewall_rule_group_association" "this" {
  count                  = local.dns_firewall_enabled ? 1 : 0
  name                   = "${var.name}-dns-firewall"
  firewall_rule_group_id = aws_route53_resolver_firewall_rule_group.this[0].id
  vpc_id                 = module.vpc.vpc_id
  priority               = 101
  mutation_protection    = "DISABLED"
  tags                   = var.tags
}

# Firewall 이 응답하지 못할 때(장애) 질의를 통과시킨다 — 가용성 우선. 기본값(DISABLED)은 전부 막는다
resource "aws_route53_resolver_firewall_config" "this" {
  count              = local.dns_firewall_enabled ? 1 : 0
  resource_id        = module.vpc.vpc_id
  firewall_fail_open = "ENABLED"
}
