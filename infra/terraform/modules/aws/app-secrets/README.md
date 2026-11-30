# modules/aws/app-secrets

Secrets Manager 빈 칸 `point-<env>/<서비스>`. 값은 Terraform 에 넣지 않는다 (state 평문 방지). 키 구성: `k8s/platform/external-secrets/README.md`.

입력·출력: `variables.tf`, `outputs.tf`. provider·backend 는 `envs/*` 에서만 선언한다.
