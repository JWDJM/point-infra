# log-firehose

CloudWatch Logs 로만 내보낼 수 있는 AWS 로그(RDS·WAF·EKS)를 구독 필터 → Firehose → S3 로 복사한다 (goal #457).
CloudWatch 로그 그룹은 그대로 두고(Grafana 조회) S3 에 장기 보관 사본을 남긴다. Athena 테이블은 #465.

| 입력 | 설명 |
|---|---|
| `name` | 전달 스트림 이름. 역할 `<name>-firehose`·`<name>-cwl`, 오류 로그 그룹 `/aws/kinesisfirehose/<name>` |
| `bucket_arn` | 대상 버킷 (`modules/aws/log-archive`) |
| `prefix` | 경로 접두어 (예: `cwlogs/rds/`) |
| `log_group_names` | 구독 필터를 붙일 로그 그룹 |

## 저장 형식
- 경로: `<prefix>YYYY/MM/DD/<스트림>-...json.gz` (Firehose 도착 시각 UTC 기준)
- 한 줄 = 구독 필터 레코드 하나 (JSON Lines, gzip)
  `{ messageType, owner, logGroup, logStream, subscriptionFilters, logEvents: [{ id, timestamp, message }] }`
- `messageType = CONTROL_MESSAGE` 는 연결 확인용 — 조회할 때 `DATA_MESSAGE` 만
- 처리 실패분: `<prefix>errors/<유형>/YYYY/MM/DD/`

## 확인
- 전달 실패 원인: CloudWatch Logs `/aws/kinesisfirehose/<name>` 의 `DestinationDelivery`
- 로그 그룹 하나에 구독 필터는 최대 2개
