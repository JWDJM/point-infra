# modules/aws/elasticache

ElastiCache for Valkey replication group (ADR-0007·0019). sg-redis 는 인바운드 규칙 없이 → cluster 계층이 노드 SG 6379 규칙 추가. 노드 수·multi_az 만 바꿔 Multi-AZ 로 전환 (primary endpoint 유지). 전송 암호화는 앱 TLS 설정 후.

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.

## CloudWatch 알람 (`alarms.tf`, #415)

`alarm_topic_arn` 을 주면 노드(`<replication_group_id>-001`, `-002` ...)마다 만든다. null 이면 없음 (dev 는 끔). 알림은 SNS → Slack (`modules/aws/alerting`, #355).

| 알람 | 지표 | 조건 | 등급 |
|---|---|---|---|
| `<node>-memory-high` | `DatabaseMemoryUsagePercentage` | > `alarm_memory_percent`(75%), 5분 × 2 | P2 |
| `<node>-evictions` | `Evictions` | 5분 합계 > 0 | P2 |
| `<node>-cpu-high` | `CPUUtilization` | > `alarm_cpu_percent`(45%), 5분 × 3 | P2 |

- CPU 기준: Valkey 는 명령 처리가 단일 스레드라 vCPU 2개 이하 노드는 AWS 권장값 `90 / vCPU 수`. 노드 타입을 바꾸면 같이 바꾼다 (vCPU 4개 이상이면 `EngineCPUUtilization` 권장)
