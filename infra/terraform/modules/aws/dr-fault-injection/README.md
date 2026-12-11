# dr-fault-injection — DR 리전 장애 주입 (#438)

AWS FIS `aws:network:disrupt-connectivity` (scope `all`) 로 prod VPC 의 **모든 서브넷** 출입 트래픽을 막아 서울 리전 장애를 재현한다.

| 막히는 서브넷 | 재현 |
|---|---|
| public (ALB) | 사용자 접속 불가 |
| app (EKS 노드·작업 서버) | 앱 다운, AWS 쪽 kubectl·ArgoCD 끊김 |
| data (RDS·ElastiCache) | GCP→RDS 복제 중단 → RPO 측정 |

- FIS 는 서브넷 NACL 을 복제해 deny 규칙을 넣어 붙이고, `duration` 이 끝나면 원래 NACL 로 되돌린다. 같은 서브넷 안 통신은 막지 않는다
- 이 모듈은 템플릿·역할만 만든다 (비용 없음, 실행 중에만 과금). **실험 시작·중지는 사람만** (AGENTS §4.1, #442)
- 자동 중지 조건 없음 (`stop_condition = none`) → 콘솔 또는 `aws fis stop-experiment --id <실험 ID>` 로 중지
- VPN 으로 들어오는 트래픽까지 막히는지는 공식 문서에 명시돼 있지 않다 → 첫 실험에서 Cloud SQL heartbeat lag 증가로 확인

```bash
# 시작 (사람만, 점검 공지·팀 합의 후)
aws fis start-experiment --experiment-template-id <experiment_template_id> --tags drill=<YYYYMMDD>
# 상태 · 시작/종료 시각 (RPO 계산의 "AWS 중단 시각")
aws fis get-experiment --id <실험 ID> --query 'experiment.{state:state.status,start:startTime,end:endTime}'
# 중지
aws fis stop-experiment --id <실험 ID>
```
