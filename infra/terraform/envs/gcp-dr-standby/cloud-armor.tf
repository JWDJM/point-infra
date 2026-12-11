# Cloud Armor 보안 정책 — DR Gateway(Global External ALB) 앞 WAF (#230)
#   AWS 리전 WAF(global/aws/waf, #209)와 같은 역할. DR 전환 때 만들면 RTO 에 더해지므로 standby 에 미리 둔다
#   연결은 k8s/overlays/gcp-dr 의 GCPBackendPolicy(securityPolicy: point-dr-armor) — GKE 가 생긴 뒤 ArgoCD 가 붙인다
#
# 규칙 대응 (AWS → GCP)
#   known_bad_inputs → 사전 구성 cve-canary (Log4j 등 알려진 CVE 패턴) — 항상 차단, 아래 고정 rule
#   common           → 사전 구성 OWASP CRS 3.3 세트 12개 (sqli·xss·lfi·rfi·rce·method·scanner·protocol·php·session·java·nodejs)
#   rate_limit       → IP 별 throttle (AWS 와 같은 2,000건/300초)
#   scanner_path     → 같은 정규식의 커스텀 규칙
#   ip_reputation    → 없음: Cloud Armor 위협 인텔리전스는 Enterprise(유료 구독) 전용
#
# rule_actions: "preview" = 차단하지 않고 로그에만 남김 (AWS COUNT), "enforce" = 차단
#   AWS prod 에서 오탐 0 을 확인하고 차단한 규칙(#398)만 enforce. 나머지는 DR 훈련 로그로 확인 후 한 줄씩 바꾼다

locals {
  armor_rule_actions = {
    common       = "preview" # AWS 도 count — Grafana 등 큰 본문 오탐 (#397)
    rate_limit   = "preview" # AWS 도 count — 부하 테스트가 IP 당 5분 2,000건을 넘는다 (#397, #452)
    scanner_path = "enforce" # AWS prod 와 같은 정규식·차단 (#398)
  }

  # 사전 구성 WAF 규칙 = OWASP ModSecurity CRS 3.3 (OWASP Top 10 대응). 규칙 하나에 서명 세트 하나
  #   sensitivity 1 = 오탐 가능성이 가장 낮은 서명만 (Cloud Armor 권장 시작값)
  armor_preconfigured = {
    sqli              = { priority = 2000, key = "common", set = "sqli-v33-stable", desc = "A03 Injection - SQL" }
    xss               = { priority = 2010, key = "common", set = "xss-v33-stable", desc = "A03 Injection - XSS" }
    lfi               = { priority = 2020, key = "common", set = "lfi-v33-stable", desc = "A01 local file inclusion" }
    rfi               = { priority = 2030, key = "common", set = "rfi-v33-stable", desc = "A03 remote file inclusion" }
    rce               = { priority = 2040, key = "common", set = "rce-v33-stable", desc = "A03 Injection - command" }
    methodenforcement = { priority = 2050, key = "common", set = "methodenforcement-v33-stable", desc = "A05 disallowed HTTP method" } # 허용 GET·HEAD·POST·OPTIONS — 우리 API 는 GET·POST 만
    scannerdetection  = { priority = 2060, key = "common", set = "scannerdetection-v33-stable", desc = "A05 security scanner" }
    protocolattack    = { priority = 2070, key = "common", set = "protocolattack-v33-stable", desc = "A05 HTTP protocol attack" }
    php               = { priority = 2080, key = "common", set = "php-v33-stable", desc = "A03 Injection - PHP" }
    sessionfixation   = { priority = 2090, key = "common", set = "sessionfixation-v33-stable", desc = "A07 session fixation" }
    java              = { priority = 2100, key = "common", set = "java-v33-stable", desc = "A03/A08 Java attack" }
    nodejs            = { priority = 2110, key = "common", set = "nodejs-v33-stable", desc = "A03 Node.js attack" }
  }

  # AWS modules/aws/waf 의 scanner_path_regex 와 같은 경로 (URL 디코드 → 소문자 뒤 검사)
  #   Cloud Armor 정규식(RE2) 제약: 캡처 그룹 불가 → (?: ), CEL 문자열이라 \\. 대신 [.]
  armor_scanner_path_regex = "/(?:[.]env|[.]git(?:/|$)|[.]aws/|[.]ds_store|wp-admin|wp-login|xmlrpc[.]php|phpmyadmin|actuator|web-inf/|cgi-bin/|server-status)"
}

resource "google_compute_security_policy" "dr" {
  name        = "point-dr-armor" # k8s/overlays/gcp-dr GCPBackendPolicy 가 이름으로 참조
  description = "DR Gateway WAF, AWS regional WAF counterpart (#230)"
  type        = "CLOUD_ARMOR"

  # 규칙에 걸린 요청은 LB 요청 로그(jsonPayload.enforcedSecurityPolicy / previewSecurityPolicy)에 남는다
  #   로그를 켜는 것은 GCPBackendPolicy 의 logging (백엔드 서비스 설정)
  advanced_options_config {
    log_level = "NORMAL"
  }

  # 알려진 CVE(Log4j 등) — 항상 차단 (AWS Known Bad Inputs 차단과 같음, #398). 서명 전체(sensitivity 지정 없음)
  #   고정 블록·고정 식으로 둔다: checkov CKV_GCP_73 이 이 식 문자열과 preview=false 를 직접 확인한다
  rule {
    action      = "deny(403)"
    priority    = 1000
    description = "Log4j and known CVE, always enforce"
    preview     = false
    match {
      expr {
        expression = "evaluatePreconfiguredWaf('cve-canary')"
      }
    }
  }

  dynamic "rule" {
    for_each = local.armor_preconfigured
    content {
      action      = "deny(403)"
      priority    = rule.value.priority
      description = rule.value.desc
      preview     = local.armor_rule_actions[rule.value.key] == "preview"
      match {
        expr {
          expression = "evaluatePreconfiguredWaf('${rule.value.set}', {'sensitivity': 1})"
        }
      }
    }
  }

  # IP 별 요청 수 제한 — 이벤트 매크로 방어. 넘은 요청만 429 (IP 전체 차단(ban)은 하지 않는다)
  #   반드시 기본 규칙 바로 앞(가장 뒤)에 둔다: throttle 은 한도 안의 요청을 conform_action(allow)으로 끝내므로
  #   enforce 로 바꾸면 이보다 뒤의 규칙은 평가되지 않는다 (AWS rate-based 는 한도 안이면 다음 규칙으로 넘어가는 것과 다름)
  rule {
    action      = "throttle"
    priority    = 9000
    description = "rate limit per IP, same as AWS 2000/300s"
    preview     = local.armor_rule_actions.rate_limit == "preview"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    rate_limit_options {
      conform_action = "allow"
      exceed_action  = "deny(429)"
      enforce_on_key = "IP"
      rate_limit_threshold {
        count        = 2000
        interval_sec = 300
      }
    }
  }

  # 스캔 경로 탐지 — 우리 앱이 쓰지 않는데 스캐너가 흔히 찔러 보는 경로. %2e·대문자 우회를 막으려고 디코드·소문자 후 검사
  #   GKE LB 헬스 체크는 Cloud Armor 를 거치지 않는다 (/actuator/health/readiness 는 막히지 않음)
  rule {
    action      = "deny(403)" # AWS WAF 차단 응답과 같은 403
    priority    = 1100
    description = "scanner path probe"
    preview     = local.armor_rule_actions.scanner_path == "preview"
    match {
      expr {
        expression = "request.path.urlDecode().lower().matches('${local.armor_scanner_path_regex}')"
      }
    }
  }

  # 기본 규칙 (필수, 가장 낮은 우선순위) — 어느 규칙에도 걸리지 않으면 통과
  rule {
    action      = "allow"
    priority    = 2147483647
    description = "default allow"
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }

  depends_on = [google_project_service.this] # compute.googleapis.com
}
