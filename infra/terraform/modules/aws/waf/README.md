# modules/aws/waf

리전 AWS WAF (ADR-0014, `docs/04-infrastructure/security.md` 엣지 계층). `global/aws/waf` 가 환경(dev·prod)마다 한 번씩 호출한다.

- Web ACL (`REGIONAL`, 기본 Allow)
  - AWS 관리형 규칙: IP Reputation(10) → Known Bad Inputs(20) → Common(30)
  - IP 별 Rate-based 규칙(40)
  - priority 0~9 는 직접 규칙 자리 (예: 관리 UI 팀 IP 제한, #206)
- `count_only = true`(기본)면 모든 규칙이 차단하지 않고 COUNT 만 한다. 로그로 오탐을 확인한 뒤 환경별로 `false` 로 바꾼다
- Gateway ALB 연결 (`alb_arn` 이 null 이면 연결하지 않음)
- CloudWatch Logs 로그 (`aws-waf-logs-<name>`). 기본은 규칙에 걸린 요청(BLOCK·COUNT)만, `authorization`·`cookie` 헤더는 가린다. 요청 샘플은 헤더 원문이 남아 끈다

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 root 에서만 선언한다.
ARN 은 계정 ID 가 들어 있어 output 으로 내보내지 않는다.
