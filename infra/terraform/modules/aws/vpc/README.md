# modules/aws/vpc

3-Tier VPC (Public / Private-App `/19` / Private-Data), NAT(환경별 1개 또는 AZ별), Data 서브넷 전용 라우트 테이블(인터넷 경로 없음), S3 Gateway 엔드포인트. 서브넷 태그: `kubernetes.io/role/elb`, `internal-elb`, `karpenter.sh/discovery`. 대역은 network-design.md.

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
