# load-generator

k6 부하 발생기 (#375). PC 한 대(약 2,000 RPS 한계)로 못 만드는 5천~2만 RPS 를 AWS 안에서 만든다 (#372).
사용 절차는 [terraform-guide "부하 발생기"](../../../../docs/04-infrastructure/terraform-guide.md) · 시나리오는 [load-test/k6](../../../../load-test/k6/README.md).

## 만드는 것

| 리소스 | 내용 |
|---|---|
| `aws_instance` × `instance_count` | AL2023, Private-App 서브넷(AZ 번갈아), Public IP 없음, IMDSv2, 루트 EBS 암호화. user-data 가 k6(고정 버전)·git 설치, 포트 범위·TIME_WAIT 재사용·파일 수 한도 튜닝 |
| `aws_iam_role` `<name>-load-generator` | `AmazonSSMManagedInstanceCore` 만 — AWS 리소스 변경 권한 없음 |
| `aws_security_group` | 인바운드 없음, 아웃바운드 HTTPS(443)만 |

## 입력·출력

- 입력: `name`, `region`, `vpc_id`, `subnet_ids`, `instance_count`(기본 0) (+ 인스턴스 타입, k6 버전)
- 출력: `instance_ids`(SSM 접속 대상), `role_arn`, `security_group_id`

## 주의

- ALB 는 NAT EIP 로 들어오는 요청만 받는다 → `alb_ingress_cidrs` 에 NAT EIP 를 사람이 추가해야 한다. NAT EIP 를 열면 VPC 안의 모든 것(EKS 파드 포함)이 NAT 를 거쳐 ALB 에 닿는다 — 테스트 후 뺀다
- WAF `rate-limit-per-ip`(IP 당 5분 2,000건)는 count 모드여야 한다 — block 이면 NAT EIP 트래픽이 막힌다
- 평소 `instance_count = 0`. role·SG 는 남는다(비용 없음)
