# alerting

AWS 가 직접 내는 알림(CloudWatch 알람, AWS Budgets, AWS Backup, EventBridge)을 SNS 토픽 하나로 모아 Slack 채널로 보낸다 (#355).
Slack 전달은 **Amazon Q Developer in chat applications**(구 AWS Chatbot)가 토픽을 구독해서 한다. k8s 안의 Prometheus 알람은 Alertmanager → Slack 웹훅으로 따로 간다 (#200).

| 리소스 | 내용 |
|---|---|
| `aws_kms_key` + alias `alias/<name>-alerts` | 토픽 암호화 키 (자동 교체). AWS 관리형 키(aws/sns)는 키 정책을 바꿀 수 없어 CloudWatch 알람이 publish 하지 못한다 |
| `aws_sns_topic` `<name>-alerts` | 알림 토픽. publish 허용: 같은 계정의 cloudwatch·budgets·backup·events 서비스 |
| `aws_iam_role` `<name>-alerts-chatbot` | 채널 역할 — `CloudWatchReadOnlyAccess` (알림 카드에 그래프 표시용) |
| `aws_chatbot_slack_channel_configuration` `<name>-alerts` | Slack 채널 ↔ 토픽 연결. 가드레일 `CloudWatchReadOnlyAccess` (미지정 시 AdministratorAccess 가 기본) |

- `slack_team_id`·`slack_channel_id` 가 비어 있으면 **토픽만** 만든다 (Slack 승인 전에도 plan·apply 가 된다)
- 채널 설정 API 는 `us-east-2`·`us-west-2`·`ap-southeast-1`·`eu-west-1` 에만 있어 `chatbot_region`(기본 us-east-2)에 만든다. 토픽은 서울 리전이어도 된다
- Lambda 로 Slack 웹훅을 부르는 방식은 쓰지 않는다 (AGENTS §2 Decision Lock, ADR-0002)

## Slack 연결 절차 (사람, 1회)

1. AWS 콘솔 → Amazon Q Developer in chat applications → **Configure new client → Slack** → 워크스페이스 OAuth 승인 (Slack 관리자 승인이 필요할 수 있다)
2. 콘솔에 보이는 워크스페이스 ID(`T...`)와 Slack 채널 ID(`C...`, 채널 정보 하단)를 확인. 비공개 채널이면 채널에서 `/invite @Amazon Q`
3. point-infra Variables 에 넣는다 (값을 Git·이슈·PR 에 쓰지 않는다)
   - `SLACK_TEAM_ID` = `T...`
   - `SLACK_ALERT_CHANNEL_IDS` = `{"prod":"C...","dev":"C..."}` (받을 환경만)
4. `terraform-apply` 를 dispatch (aws-dev/20-data, aws-prod/20-data) → 채널 설정 생성
5. Slack 채널에서 `@Amazon Q preferences` → **Display notification updates in threads and main channel** 선택
   - 기본값(threads)이면 같은 알람의 다음 알림(ALARM↔OK)이 첫 메시지의 **스레드 댓글로만** 달려서 채널에 새 알림이 안 뜬다 (#355, 2026-12-09 KST 확인)
   - Slack 앱 알림을 받으려면 채널 알림 설정을 "모든 새 메시지"로 둔다

## 수신 확인

```bash
# 1) 콘솔의 채널 설정 → "Send test message"
# 2) 실제 알람 형식: 이 토픽을 쓰는 알람의 상태를 강제로 바꾼다 (다음 평가 때 원래 상태로 돌아간다)
#    sns publish 로 아무 텍스트나 보내면 Q Developer 가 모르는 형식이라 Slack 에 표시되지 않을 수 있다
aws cloudwatch set-alarm-state --alarm-name <알람> --state-value ALARM --state-reason "Slack 수신 테스트"
```

Slack 에 안 보이면: env 의 `chatbot_logging_level = "INFO"` 로 apply 한 뒤 `aws logs tail /aws/chatbot/<name>-alerts --region us-east-1` 로 Amazon Q 가 받은 이벤트와 보낸 채널·스레드를 확인한다 (로그는 us-east-1 에만 쌓인다). 확인 후 ERROR 로 되돌린다.

## 쓰는 법

```hcl
resource "aws_cloudwatch_metric_alarm" "example" {
  # ...
  alarm_actions = [module.alerting.topic_arn]
  ok_actions    = [module.alerting.topic_arn]
}
```
