# modules/aws/log-archive

AWS 로그 장기 보관 S3 버킷 (goal #457, #458). `envs/aws-<env>/20-data` 에서 호출한다.
버킷 이름 `point-<env>-log-archive-<계정 ID>` — 계정 ID 는 apply 시점에 읽는다 (#100).

- **Object Lock GOVERNANCE** (위변조 방지) — 버킷 생성 때만 켤 수 있다. COMPLIANCE 는 root 도 못 지워 쓰지 않는다
  - dev 는 1일: 서비스별 로그 전달이 Object Lock 버킷에서 되는지 시험하는 곳 (공식 문서로 확인되지 않음, #458)
  - prod 는 365일
- 수명 주기 — (선택) Glacier Instant Retrieval → 삭제, 이전 버전·삭제 마커·미완료 업로드 정리
- SSE-S3, 공개 차단, HTTPS 전용. 서비스별 전달 허용은 `extra_policy_documents` 로 합친다
- `force_destroy = false` 고정 — Object Lock 객체는 어차피 보존 기간 동안 지워지지 않는다

입력·출력: `variables.tf`, `outputs.tf`.
