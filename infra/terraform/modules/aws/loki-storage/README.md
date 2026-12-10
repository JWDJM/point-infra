# modules/aws/loki-storage

Loki 로그 저장 S3 버킷 (ADR-0026). 암호화(SSE-S3), 공개 차단, HTTPS 강제, 버전 관리(이전 버전 7일), 수명 주기 안전망(끝나지 않은 멀티파트 1일 정리 포함, #330). `envs/aws-<env>/20-data` 에서 호출한다.
버킷 이름 `point-<env>-loki-<계정 ID>` — 계정 ID 는 apply 시점에 읽는다 (#100).

권한(Pod Identity)과 Loki Application 은 `modules/aws/observability` (30-cluster). 입력·출력: `variables.tf`, `outputs.tf`.
