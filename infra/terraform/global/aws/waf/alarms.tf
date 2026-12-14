# 입구(ALB · WAF) CloudWatch 알람 (#404) → SNS 토픽 point-<env>-alerts (envs/aws-<env>/20-data, #355) → Slack
#   ALB 는 LBC 가 만들어서 Terraform 이 이름(해시 포함 ID)을 모른다 → main.tf 가 태그로 찾은 ALB 를 그대로 쓴다
#   ALB 가 다시 만들어지면 이 root 를 다시 apply 해야 알람 대상도 바뀐다 (WAF 연결과 같음)
#   locals.environments.<env>.alarms 가 null 인 환경은 만들지 않는다 (dev 는 끔 — 알림 피로, RDS 알람 #140 과 같음)
#   주의: 같은 ALB 뒤에 Grafana(/grafana)·ArgoCD(/argocd)도 있어서 요청 수·4xx·5xx 에 섞인다 (#357) → 건수 기준을 여유 있게 잡았다
#   기준값은 첫 값이다. 메인 대시보드 ALB 타일로 실제 값을 보고 조정한다

locals {
  # 알람을 켜고, ALB 를 찾은 환경만
  alarm_envs = {
    for env, cfg in local.environments : env => cfg.alarms
    if cfg.alarms != null && contains(keys(local.gateway_alb_arns), env)
  }
}

# 알람 지표의 LoadBalancer 차원 값(app/<이름>/<ID>)을 얻으려고 ARN 으로 다시 조회한다
data "aws_lb" "gateway" {
  for_each = local.alarm_envs
  arn      = local.gateway_alb_arns[each.key]
}

# 토픽은 envs/aws-<env>/20-data 가 만든다 (#355). 이름으로 찾는다 — 계정 ID 가 든 ARN 을 레포에 두지 않는다
data "aws_sns_topic" "alerts" {
  for_each = local.alarm_envs
  name     = "point-${each.key}-alerts"
}

# P1 5xx 급증 — ALB 가 만든 5xx(502·503·504: 대상 없음·타임아웃)는 앱 지표에 찍히지 않아 Prometheus 알람이 못 본다
#   기준은 Prometheus PointServiceErrorBurst(2분 동안 20건)와 같다
resource "aws_cloudwatch_metric_alarm" "alb_5xx_burst" {
  for_each = local.alarm_envs

  alarm_name          = "point-${each.key}-alb-5xx-burst"
  alarm_description   = "[P1] ALB 5xx 급증 — ALB 가 만든 5xx + 앱 5xx 가 2분 동안 ${each.value.alb_5xx_per_2m}건 이상. ALB 5xx 가 많으면 대상(파드) 없음·타임아웃, 앱 5xx 가 많으면 앱 오류 (#404)"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.alb_5xx_per_2m
  evaluation_periods  = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.alerts[each.key].arn]
  ok_actions          = [data.aws_sns_topic.alerts[each.key].arn]
  tags                = { env = each.key }

  metric_query {
    id          = "total"
    expression  = "FILL(elb, 0) + FILL(target, 0)"
    label       = "5xx (ALB + 앱)"
    return_data = true
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = { LoadBalancer = data.aws_lb.gateway[each.key].arn_suffix }
      stat        = "Sum"
      period      = 120
    }
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = { LoadBalancer = data.aws_lb.gateway[each.key].arn_suffix }
      stat        = "Sum"
      period      = 120
    }
  }
}

# P2 4xx 다량 — 스캔·무차별 요청 (없는 경로 404, 인증 실패 401·403, WAF 차단 403)
#   1분짜리 튐(토큰 만료가 한꺼번에 나는 경우 등)은 넘기고 2분 연속일 때만
resource "aws_cloudwatch_metric_alarm" "alb_4xx_surge" {
  for_each = local.alarm_envs

  alarm_name          = "point-${each.key}-alb-4xx-surge"
  alarm_description   = "[P2] ALB 4xx 다량 — ALB 4xx + 앱 4xx 가 분당 ${each.value.alb_4xx_per_min}건 이상 2분 연속. 스캔·무차별 요청 의심 → WAF 로그 aws-waf-logs-point-${each.key} 에서 IP·경로 확인 (#404)"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.alb_4xx_per_min
  evaluation_periods  = 2
  datapoints_to_alarm = 2
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.alerts[each.key].arn]
  ok_actions          = [data.aws_sns_topic.alerts[each.key].arn]
  tags                = { env = each.key }

  metric_query {
    id          = "total"
    expression  = "FILL(elb, 0) + FILL(target, 0)"
    label       = "4xx (ALB + 앱)"
    return_data = true
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_4XX_Count"
      dimensions  = { LoadBalancer = data.aws_lb.gateway[each.key].arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_4XX_Count"
      dimensions  = { LoadBalancer = data.aws_lb.gateway[each.key].arn_suffix }
      stat        = "Sum"
      period      = 60
    }
  }
}

# P3 스캔 경로 탐지 — Gateway 가 / 를 web(SPA)으로 보내서 /.env · /wp-admin 같은 스캔이 200 을 받으면 4xx 알람에 안 잡힌다
#   WAF scanner-path-probe 규칙(modules/aws/waf)이 응답과 관계없이 경로로 센다. COUNT 면 CountedRequests, BLOCK 이면 BlockedRequests → 둘을 더한다
resource "aws_cloudwatch_metric_alarm" "waf_scanner_path" {
  for_each = local.alarm_envs

  alarm_name          = "point-${each.key}-waf-scanner-path"
  alarm_description   = "[P3] 스캔 경로 요청 — 앱이 쓰지 않는 경로(/.env, /wp-admin 등)가 5분 동안 ${each.value.scanner_path_per_5m}건 이상. WAF 로그(라벨 point:scanner-path)에서 IP 확인 (#404)"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.scanner_path_per_5m
  evaluation_periods  = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.alerts[each.key].arn]
  ok_actions          = [data.aws_sns_topic.alerts[each.key].arn]
  tags                = { env = each.key }

  metric_query {
    id          = "total"
    expression  = "FILL(counted, 0) + FILL(blocked, 0)"
    label       = "스캔 경로 요청"
    return_data = true
  }
  metric_query {
    id = "counted"
    metric {
      namespace   = "AWS/WAFV2"
      metric_name = "CountedRequests"
      dimensions  = { WebACL = module.waf[each.key].web_acl_metric_name, Rule = module.waf[each.key].scanner_path_metric_name, Region = var.region }
      stat        = "Sum"
      period      = 300
    }
  }
  metric_query {
    id = "blocked"
    metric {
      namespace   = "AWS/WAFV2"
      metric_name = "BlockedRequests"
      dimensions  = { WebACL = module.waf[each.key].web_acl_metric_name, Rule = module.waf[each.key].scanner_path_metric_name, Region = var.region }
      stat        = "Sum"
      period      = 300
    }
  }
}

# P2 IP 당 요청 한도 초과 — 어떤 IP 가 rate_limit_window(5분) 동안 rate_limit(2,000)건을 넘김. 이벤트 매크로·무차별 대입 의심 (#535)
#   rate-limit-per-ip 규칙은 한도를 넘은 IP 의 요청에만 매칭된다 → 매칭이 1건이라도 있으면 한도를 넘은 IP 가 있다는 뜻
#   COUNT 면 CountedRequests(막지 않고 셈), BLOCK 이면 BlockedRequests → scanner_path 알람처럼 둘을 더해 모드와 관계없이 울린다
#   부하 테스트(부하 발생기 NAT EIP)에도 울린다 — 테스트 공지가 있으면 무시
#   Rule 차원 값은 modules/aws/waf 의 metric_name(<name>-rate-limit-per-ip)과 같아야 한다. 모듈 출력으로 받지 않은 이유:
#   modules/aws 를 바꾸면 CI 가 AWS root 전부를 apply 한다 (terraform-apply.yml) → 이 root 만 바꾸려고 이름을 여기서 만든다
resource "aws_cloudwatch_metric_alarm" "waf_rate_limit" {
  for_each = local.alarm_envs

  alarm_name          = "point-${each.key}-waf-rate-limit"
  alarm_description   = "[P2] IP 당 요청 한도 초과 — IP 하나가 5분에 ${local.environments[each.key].rate_limit}건을 넘김 (rate-limit-per-ip 매칭 5분 ${each.value.rate_limit_hits_per_5m}건 이상). WAF 로그 aws-waf-logs-point-${each.key} 에서 rate-limit-per-ip 로 IP·경로 확인 → 매크로면 차단 검토, 부하 테스트·공유 IP 면 무시 (#535)"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.rate_limit_hits_per_5m
  evaluation_periods  = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.alerts[each.key].arn]
  ok_actions          = [data.aws_sns_topic.alerts[each.key].arn]
  tags                = { env = each.key }

  metric_query {
    id          = "total"
    expression  = "FILL(counted, 0) + FILL(blocked, 0)"
    label       = "IP 당 한도 초과 요청"
    return_data = true
  }
  metric_query {
    id = "counted"
    metric {
      namespace   = "AWS/WAFV2"
      metric_name = "CountedRequests"
      dimensions  = { WebACL = module.waf[each.key].web_acl_metric_name, Rule = "point-${each.key}-rate-limit-per-ip", Region = var.region }
      stat        = "Sum"
      period      = 300
    }
  }
  metric_query {
    id = "blocked"
    metric {
      namespace   = "AWS/WAFV2"
      metric_name = "BlockedRequests"
      dimensions  = { WebACL = module.waf[each.key].web_acl_metric_name, Rule = "point-${each.key}-rate-limit-per-ip", Region = var.region }
      stat        = "Sum"
      period      = 300
    }
  }
}

# P3 트래픽 급증 — 초당 요청 수가 기준 이상 (1분 합계 ÷ 60). 출석·퀴즈 이벤트 피크·부하 테스트에도 울린다 → 참고 등급
resource "aws_cloudwatch_metric_alarm" "alb_traffic_surge" {
  for_each = local.alarm_envs

  alarm_name          = "point-${each.key}-alb-traffic-surge"
  alarm_description   = "[P3] 트래픽 급증 — ALB 요청이 초당 ${each.value.requests_per_sec}건 이상 (1분 평균). 이벤트 시간·부하 테스트가 아니면 메인 대시보드에서 확장(파드·노드)과 WAF 를 확인 (#404)"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = each.value.requests_per_sec * 60
  evaluation_periods  = 1
  namespace           = "AWS/ApplicationELB"
  metric_name         = "RequestCount"
  dimensions          = { LoadBalancer = data.aws_lb.gateway[each.key].arn_suffix }
  statistic           = "Sum"
  period              = 60
  treat_missing_data  = "notBreaching"
  alarm_actions       = [data.aws_sns_topic.alerts[each.key].arn]
  ok_actions          = [data.aws_sns_topic.alerts[each.key].arn]
  tags                = { env = each.key }
}
