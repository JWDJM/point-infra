# modules/aws/waf

리전 AWS WAF (ADR-0014, `docs/04-infrastructure/security.md` 엣지 계층). `global/aws/waf` 가 환경(dev·prod)마다 한 번씩 호출한다.

- Web ACL (`REGIONAL`, 기본 Allow)
  - AWS 관리형 규칙: IP Reputation(10) → Known Bad Inputs(20) → Common(30)
  - IP 별 Rate-based 규칙(40)
  - 스캔 경로 탐지 규칙 `scanner-path-probe`(50): 우리 앱이 쓰지 않는 `/.env`, `/.git`, `/actuator`, `/wp-admin`, `/phpmyadmin`, `/web-inf/` 등 (URL 디코드·소문자 변환 후 검사). 매치하면 라벨 `point:scanner-path` 를 붙인다 — 관리형 규칙에 안 걸리는 조용한 경로 탐색도 COUNT 로그에 남기기 위해서
  - priority 0~9 는 직접 규칙 자리 (예: 관리 UI 팀 IP 제한, #206)
- `rule_actions` 로 **규칙마다** `count`(관찰) / `block`(차단)을 정한다. 키: `ip_reputation`, `known_bad_inputs`, `common`, `rate_limit`, `scanner_path`. 빠진 키와 기본값은 `count`. 로그로 오탐을 확인한 규칙부터 하나씩 `block` 으로 바꾸고, 문제가 생기면 그 규칙만 `count` 로 되돌린다
- Gateway ALB 연결 (`alb_arn` 이 null 이면 연결하지 않음)
- CloudWatch Logs 로그 (`aws-waf-logs-<name>`). 기본은 규칙에 걸린 요청(BLOCK·COUNT)만, `authorization`·`cookie` 헤더는 가린다. 요청 샘플은 헤더 원문이 남아 끈다

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 root 에서만 선언한다.
ARN 은 계정 ID 가 들어 있어 output 으로 내보내지 않는다.
