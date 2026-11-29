# modules/aws/elasticache

ElastiCache for Valkey replication group (ADR-0007·0019). sg-redis 는 인바운드 규칙 없이 → cluster 계층이 노드 SG 6379 규칙 추가. 노드 수·multi_az 만 바꿔 Multi-AZ 로 전환 (primary endpoint 유지). 전송 암호화는 앱 TLS 설정 후.

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
