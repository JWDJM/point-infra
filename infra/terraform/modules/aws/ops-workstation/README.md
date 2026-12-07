# ops-workstation

팀 공용 Terraform 작업 서버 (#232). 30-cluster 의 plan·apply 를 특정 노트북이 아니라 VPC 안의 이 서버에서 한다.
사용 절차는 [terraform-guide "30-cluster 를 실행하는 곳"](../../../../docs/04-infrastructure/terraform-guide.md).

## 만드는 것

| 리소스 | 내용 |
|---|---|
| `aws_instance` | AL2023, Private-App 서브넷, Public IP 없음, IMDSv2 필수, 루트 EBS 암호화. user-data 가 terraform·kubectl·helm 을 고정 버전으로 설치하고 `point-tf` 도우미를 둔다 |
| `aws_iam_role` `<name>-ops-terraform` | EC2 신뢰. `AmazonSSMManagedInstanceCore` + `AdministratorAccess` + deny 가드레일 (장기 자격 증명 생성 금지, state 버킷 보호, 자기 역할 변경 금지) — CI apply 역할(`global/aws/github-oidc`)과 같은 수준 |
| `aws_security_group` | 인바운드 없음, 아웃바운드 HTTPS(443)만 |

## 입력·출력

- 입력: `name`, `env`, `region`, `vpc_id`, `subnet_id`, `state_bucket` (+ 도구 버전, 인스턴스 타입)
- 출력: `role_arn`(30-cluster Access Entry), `security_group_id`(30-cluster 클러스터 SG 443 허용), `instance_id`(SSM 접속 대상)

## 주의

- 접속할 수 있는 사람(`ssm:StartSession`)이 곧 apply 할 수 있는 사람이다. 접속 권한을 좁게 준다
- AMI 는 `ignore_changes` — 새 AMI 로 바꾸려면 서버를 교체(`-replace`)한다. 도구 버전·user-data 변경은 자동 교체
