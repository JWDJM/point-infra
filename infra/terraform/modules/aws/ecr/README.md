# modules/aws/ecr

ECR 리포지토리 (IMMUTABLE 태그, push 시 스캔, KMS 암호화, 최근 N개 보존). dev·prod 공용 (`global/aws/ecr`).

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
