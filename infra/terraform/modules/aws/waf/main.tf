# 리전 WAF: Web ACL + Gateway ALB 연결 + 로그 (ADR-0014, docs/04-infrastructure/security.md 엣지 계층)
#
# ALB 는 Terraform 이 아니라 AWS Load Balancer Controller 가 Gateway 를 보고 만든다.
# Gateway(LoadBalancerConfiguration)에 Web ACL 을 넣지 않고 Terraform 이 ALB 에 직접 연결한다 — 공개 레포에 계정 ID 를 두지 않기 위해 (ADR-0014)
# 트래픽 순서는 Internet → IGW → WAF(검사) → ALB 리스너. WAF 는 VPC 안의 장비가 아니라 ALB 에 연결되는 리전 리소스다

locals {
  # AWS 관리형 규칙 그룹 (security.md: IP Reputation, Common, Known Bad Inputs)
  #   key 는 var.rule_actions 의 키. name·priority·지표 이름은 #209 때와 같다 (바꾸면 지표가 끊긴다)
  #   priority 0~9 는 비워 둔다: 팀 IP 허용·차단 같은 직접 규칙을 관리형 규칙보다 먼저 평가하게 넣을 자리 (#206)
  managed_rule_groups = {
    ip_reputation    = { name = "AWSManagedRulesAmazonIpReputationList", priority = 10 } # 봇·위협 정보·정찰(스캔)에 등록된 IP
    known_bad_inputs = { name = "AWSManagedRulesKnownBadInputsRuleSet", priority = 20 }  # Log4j 등 알려진 공격 패턴
    common           = { name = "AWSManagedRulesCommonRuleSet", priority = 30 }          # OWASP Top 10 계열 (XSS, LFI, 큰 본문 등)
    sqli             = { name = "AWSManagedRulesSQLiRuleSet", priority = 35 }            # SQL Injection (Common 에는 없다, #558)
  }
  rate_rule_priority         = 40
  auth_rate_rule_priority    = 41
  scanner_path_rule_priority = 50

  # 관리형 그룹 안에서 이 규칙만 count 로 덮어쓴다 (그룹을 통째로 count 로 두지 않기 위해, #558)
  #   그룹이 count 일 때는 효과가 없다 — 그룹이 block 일 때 오탐 규칙만 빼는 용도
  managed_rule_count_overrides = {
    common = var.common_count_rules
  }

  # 인증 경로 rate limit 대상 (URL 디코드·소문자 후 검사). 끝 슬래시 우회도 같이 잡는다
  auth_path_regex = "^/api/auth/(login|signup)/?$"

  # 스캔 경로 탐지: 우리 앱(Gateway 경로 /api/**, / → web)이 쓰지 않는데 스캐너가 흔히 찔러 보는 경로
  #   관리형 규칙에 안 걸리는 조용한 경로 탐색도 COUNT 로그(라벨 point:scanner-path)에 남기려는 규칙이다
  #   URI 경로를 URL 디코드 → 소문자로 바꾼 뒤 검사하므로 패턴은 소문자로 쓴다. ALB 헬스 체크(/actuator/health/*)는 WAF 를 거치지 않는다
  scanner_path_regex = "/(\\.env|\\.git(/|$)|\\.aws/|\\.ds_store|wp-admin|wp-login|xmlrpc\\.php|phpmyadmin|actuator|web-inf/|cgi-bin/|server-status)"
}

# 요청 샘플(sampled_requests)은 끈다: 샘플에는 Authorization·Cookie 원문이 남고 redacted_fields 는 로그에만 적용된다
#   오탐 확인은 헤더를 가린 CloudWatch Logs(아래)와 CloudWatch 지표로 한다

resource "aws_wafv2_web_acl" "this" {
  name        = "${var.name}-web-acl"
  description = "Gateway ALB regional WAF, ADR-0014"
  scope       = "REGIONAL"
  tags        = var.tags

  # 어느 규칙에도 걸리지 않으면 통과
  default_action {
    allow {}
  }

  dynamic "rule" {
    for_each = local.managed_rule_groups
    content {
      name     = rule.value.name
      priority = rule.value.priority

      # 관리형 규칙 그룹은 action 대신 override_action: none = 그룹의 차단 동작 그대로, count = 차단하지 않고 집계만
      override_action {
        dynamic "none" {
          for_each = var.rule_actions[rule.key] == "block" ? [1] : []
          content {}
        }
        dynamic "count" {
          for_each = var.rule_actions[rule.key] == "count" ? [1] : []
          content {}
        }
      }

      statement {
        managed_rule_group_statement {
          vendor_name = "AWS"
          name        = rule.value.name

          dynamic "rule_action_override" {
            for_each = toset(lookup(local.managed_rule_count_overrides, rule.key, []))
            content {
              name = rule_action_override.value
              action_to_use {
                count {}
              }
            }
          }
        }
      }

      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = "${var.name}-${rule.value.name}"
        sampled_requests_enabled   = false
      }
    }
  }

  # IP 별 요청 수 제한 — 이벤트 매크로 방어 (architecture-overview.md). 임계값은 부하 테스트로 정한다
  #   클라이언트 IP 기준: ALB 앞에 CloudFront 가 없으므로(ADR-0015) WAF 가 보는 출발지 IP 가 곧 클라이언트 IP
  rule {
    name     = "rate-limit-per-ip"
    priority = local.rate_rule_priority

    action {
      dynamic "block" {
        for_each = var.rule_actions.rate_limit == "block" ? [1] : []
        content {}
      }
      dynamic "count" {
        for_each = var.rule_actions.rate_limit == "count" ? [1] : []
        content {}
      }
    }

    statement {
      rate_based_statement {
        limit                 = var.rate_limit
        evaluation_window_sec = var.rate_limit_window_sec
        aggregate_key_type    = "IP"
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name}-rate-limit-per-ip"
      sampled_requests_enabled   = false
    }
  }

  # 인증 경로(POST /api/auth/login·signup) 전용 IP 별 rate limit — 비밀번호 대입·가입 남용 방어 (#558)
  #   전체 한도(rate-limit-per-ip)보다 훨씬 낮다. 공유 IP(교육장)·부하 테스트(로그인 반복)가 걸릴 수 있어 count 로 시작한다
  rule {
    name     = "rate-limit-auth"
    priority = local.auth_rate_rule_priority

    action {
      dynamic "block" {
        for_each = var.rule_actions.rate_limit_auth == "block" ? [1] : []
        content {}
      }
      dynamic "count" {
        for_each = var.rule_actions.rate_limit_auth == "count" ? [1] : []
        content {}
      }
    }

    statement {
      rate_based_statement {
        limit                 = var.rate_limit_auth
        evaluation_window_sec = var.rate_limit_window_sec
        aggregate_key_type    = "IP"

        # 이 요청만 센다: POST 이고 경로가 인증 경로
        scope_down_statement {
          and_statement {
            statement {
              byte_match_statement {
                search_string         = "POST"
                positional_constraint = "EXACTLY"
                field_to_match {
                  method {}
                }
                text_transformation {
                  priority = 0
                  type     = "NONE"
                }
              }
            }
            statement {
              regex_match_statement {
                regex_string = local.auth_path_regex
                field_to_match {
                  uri_path {}
                }
                text_transformation {
                  priority = 0
                  type     = "URL_DECODE"
                }
                text_transformation {
                  priority = 1
                  type     = "LOWERCASE"
                }
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name}-rate-limit-auth"
      sampled_requests_enabled   = false
    }
  }

  # 스캔 경로 탐지 (위 locals.scanner_path_regex). count 면 막지 않고 라벨만 붙여 로그에 남긴다 → 스캐너 IP 를 찾는 용도
  #   block 으로 바꾸면 이 경로 요청만 403. IP 자체를 막는 규칙은 아니다
  rule {
    name     = "scanner-path-probe"
    priority = local.scanner_path_rule_priority

    action {
      dynamic "block" {
        for_each = var.rule_actions.scanner_path == "block" ? [1] : []
        content {}
      }
      dynamic "count" {
        for_each = var.rule_actions.scanner_path == "count" ? [1] : []
        content {}
      }
    }

    statement {
      regex_match_statement {
        regex_string = local.scanner_path_regex

        field_to_match {
          uri_path {}
        }

        # %2e 같은 인코딩, 대문자(/.ENV, /WEB-INF) 우회를 막는다
        text_transformation {
          priority = 0
          type     = "URL_DECODE"
        }
        text_transformation {
          priority = 1
          type     = "LOWERCASE"
        }
      }
    }

    # Logs Insights 에서 filter @message like /point:scanner-path/ 로 찾는다
    rule_label {
      name = "point:scanner-path"
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name}-scanner-path-probe"
      sampled_requests_enabled   = false
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name}-web-acl"
    sampled_requests_enabled   = false
  }
}

# Gateway ALB 연결. ALB 가 다시 만들어지면(30-cluster 재생성 등) ARN 이 바뀌므로 이 root 를 다시 apply 해야 붙는다
#   LBC 는 Gateway 에 WAF 설정이 없으면 ALB 의 기존 연결을 건드리지 않는다 (LBC v2.8.2+, GHSA-rjfv-pjvx-mjgv)
resource "aws_wafv2_web_acl_association" "this" {
  count        = var.alb_arn == null ? 0 : 1
  resource_arn = var.alb_arn
  web_acl_arn  = aws_wafv2_web_acl.this.arn
}

# WAF 로그. CloudWatch Logs 로그 그룹 이름은 aws-waf-logs- 로 시작해야 한다 (AWS WAF 요구 사항)
#   로그 그룹 resource policy 는 AWS WAF 가 로깅을 켤 때 자동으로 만든다 (apply 역할에 logs:PutResourcePolicy 필요)
resource "aws_cloudwatch_log_group" "this" {
  name              = "aws-waf-logs-${var.name}"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_wafv2_web_acl_logging_configuration" "this" {
  resource_arn            = aws_wafv2_web_acl.this.arn
  log_destination_configs = [aws_cloudwatch_log_group.this.arn]

  # 토큰·세션 쿠키는 로그에 남기지 않는다 (헤더 이름은 소문자)
  redacted_fields {
    single_header { name = "authorization" }
  }
  redacted_fields {
    single_header { name = "cookie" }
  }

  # 기본은 규칙에 걸린 요청만 남긴다. 걸리지 않은 정상 요청(ALLOW)은 버린다
  dynamic "logging_filter" {
    for_each = var.log_all_requests ? [] : [1]
    content {
      default_behavior = "DROP"

      filter {
        behavior    = "KEEP"
        requirement = "MEETS_ANY"
        condition {
          action_condition { action = "BLOCK" }
        }
        condition {
          action_condition { action = "COUNT" }
        }
      }
    }
  }
}
