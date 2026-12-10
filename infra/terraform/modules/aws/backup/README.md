# backup

AWS Backup vault·plan·selection (#236). RDS 자체 자동 백업(PITR)과 별개로, 더 긴 보관과 백업 정책 관리를 맡는다.

| 리소스 | 내용 |
|---|---|
| `aws_kms_key` + alias `alias/<name>-backup` | vault 암호화 키 (자동 교체). 키 정책은 AWS 기본 정책과 같은 내용을 명시 (#329) |
| `aws_backup_vault` `<name>-backup-vault` | 복구 지점 저장소 |
| `aws_backup_plan` `<name>-backup-plan` | 일간: 매일 02:00 KST (`schedule`), `retention_days`(기본 35일) / 월간: 매월 1일 02:00 KST (`monthly_schedule`), `monthly_retention_days`(기본 365일) |
| `aws_backup_selection` | `resource_arn_patterns`(기본 RDS DB) **AND** `selection_tags` 를 모두 가진 리소스 |
| `aws_iam_role` `<name>-backup` | AWS Backup 서비스 역할 (백업·복원 관리형 정책) |
| `aws_cloudwatch_event_rule` `<name>-backup-job-failed` + target | `alert_topic_arn` 을 주면: 이 vault 의 백업 작업이 FAILED·ABORTED·EXPIRED 면 SNS → Slack (#419) |

- 공용 계정이라 태그 하나(`Backup=daily`)만으로 고르면 다른 사용처 리소스까지 들어온다 → `project` 태그를 함께 건다
- RDS 스냅샷은 RDS 자체 KMS 키로 암호화된다 (vault 키는 독립 암호화를 지원하는 리소스용)
- RDS 자동 백업(PITR)은 끄지 않는다 — 초 단위 복구는 PITR 만 가능 (AWS Backup 은 하루 1번 시점). AWS Backup 의 연속 백업(PITR)은 RDS `backup_retention_period` 를 덮어써 Terraform 과 충돌하므로 쓰지 않는다
- 실패 알림은 vault 알림(`aws_backup_vault_notifications`)이 아니라 EventBridge 규칙으로 보낸다 — Amazon Q(Slack)가 Backup vault 알림 형식을 표시하지 못할 수 있다. 실패를 일부러 만들기 어렵고 `aws.` source 이벤트는 직접 보낼 수 없어 수신 테스트는 하지 않았다 (#419)
- 후속(범위 밖): vault lock, 다른 계정·리전 복사
