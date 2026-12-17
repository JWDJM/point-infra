locals {
  tags = {
    project     = "point-platform"
    env         = "shared" # 리소스마다 module 의 tags 로 dev·prod 를 덮어쓴다
    layer       = "global-waf"
    managed-by  = "terraform"
    cost-center = "portfolio"
  }

  # 환경별 값 (ADR-0023: 환경 차이는 root 의 module 인자로만)
  #   rule_actions: 규칙별 "count"(관찰) / "block"(차단). 빠진 키는 count. 로그로 오탐을 확인한 규칙만 dev → prod 순으로 block 으로 바꾼다
  #     키 설명: modules/aws/waf/variables.tf. 바꿀 때는 그 규칙 한 줄만 바꾸고, 롤백도 그 줄만 count 로 되돌린다
  #   alarms: 입구(ALB·WAF) 알람 기준값 (alarms.tf). null 이면 그 환경은 알람을 만들지 않는다
  #   rate_limit: IP 하나가 rate_limit_window_sec(기본 300초) 동안 보낼 수 있는 요청 수. k6 부하 테스트 결과로 조정 (#17)
  #   rate_limit_auth: 위와 같지만 POST /api/auth/login·signup 만 센다 (#558)
  environments = {
    prod = {
      cluster     = "point-prod-eks"
      require_alb = true # 운영 ALB 를 못 찾으면 연결을 지우지 않고 plan 을 실패시킨다
      rule_actions = {
        ip_reputation    = "count"
        known_bad_inputs = "block" # prod 7일 매칭 4건, 모두 /.git 스캔·오탐 0 (#398)
        common           = "count" # dev 에서 SizeRestrictions_BODY 만 뺀 block 을 관찰한 뒤 전환 (#558)
        sqli             = "count" # 새 규칙 — dev block 관찰 후 전환 (#558)
        rate_limit       = "count" # [임시] 부하 중 DR 전환 테스트(1,000 RPS, PC 1대 = IP 1개) 동안만 — 끝나면 바로 block 으로 원복 (#372). 원래 block: 정상 사용자 5분 최대 440건, 매크로 가정 IP 10,645건 (#407)
        scanner_path     = "block" # 위와 같음 — dev 먼저 차단·관찰 후 전환 (#398)
        rate_limit_auth  = "count" # 인증 경로 전용 한도 — 공유 IP·부하 테스트 영향을 로그로 본 뒤 block (#558)
      }
      rate_limit         = 2000
      rate_limit_auth    = 100 # IP 당 5분 POST /api/auth/login·signup 요청 수 (#558)
      log_retention_days = 30
      # WAF 로그 S3 사본 (#462) — 구독 필터 → Firehose → 로그 아카이브 cwlogs/waf/ (Firehose → Object Lock 버킷 dev 확인 2026-12-11, #463)
      log_archive_to_s3 = true
      # 입구 CloudWatch 알람 (alarms.tf, #404). 첫 값 — 메인 대시보드 ALB 타일로 실제 값을 보고 조정한다
      alarms = {
        alb_5xx_per_2m         = 20  # ALB 5xx + 앱 5xx, 2분 합계 — Prometheus PointServiceErrorBurst 와 같은 기준
        alb_4xx_per_min        = 100 # ALB 4xx + 앱 4xx, 분당 — 2분 연속일 때만
        scanner_path_per_5m    = 20  # WAF 스캔 경로 규칙, 5분 합계
        rate_limit_hits_per_5m = 1   # WAF rate-limit-per-ip 매칭, 5분 합계 — 1건이면 한도를 넘은 IP 가 있다 (#535)
        requests_per_sec       = 500 # ALB 요청, 1분 평균 초당
      }
    }
    dev = {
      cluster     = "point-dev-eks"
      require_alb = false # dev 는 30-cluster 를 지울 수 있다 → ALB 가 없으면 연결만 건너뜀
      rule_actions = {
        ip_reputation    = "count"
        known_bad_inputs = "block" # #397 로그 분석: 오탐 0 (#398)
        common           = "block" # Grafana PATCH 오탐(SizeRestrictions_BODY, #397)은 모듈 common_count_rules 로 count, 나머지 차단 (#558)
        sqli             = "block" # 새 규칙 — dev 에서 먼저 차단·관찰 (#558)
        rate_limit       = "block" # prod 와 같이 전환 (#407). 부하 테스트가 IP 당 5분 2,000건을 넘는다 (#397) → 테스트 전에는 count 로
        scanner_path     = "block" # #397 로그 분석: 오탐 0 (#398)
        rate_limit_auth  = "count" # prod 와 같음 (#558)
      }
      rate_limit         = 2000
      rate_limit_auth    = 100
      log_retention_days = 7
      log_archive_to_s3  = true # WAF 로그 S3 사본 (#462)
      alarms             = null # dev 는 알람을 끈다 (알림 피로, RDS 알람 #140 과 같음)
    }
  }

  # 환경 => Gateway ALB ARN. ALB 가 없는 환경은 빠진다 (그 환경은 Web ACL 만 만들고 연결하지 않음)
  # 같은 태그의 ALB 가 둘 이상이면 one() 이 실패한다 → 어느 ALB 인지 모르는 채로 연결하지 않는다
  gateway_alb_arns = {
    for env, lbs in data.aws_lbs.gateway :
    env => one(lbs.arns) if length(lbs.arns) > 0
  }
}
