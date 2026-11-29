# Secrets Manager "빈 칸" — 이름만 만들고 값은 넣지 않는다 (값을 Terraform 으로 넣으면 state 에 평문으로 남는다)
# 값은 운영자가 put-secret-value 로 넣고, 클러스터에서는 External Secrets 가 K8s Secret 으로 만든다
# 키 구성: k8s/platform/external-secrets/README.md
resource "aws_secretsmanager_secret" "this" {
  for_each = var.secrets

  name                    = "${var.name}/${each.key}" # point-<env>/<서비스>
  description             = each.value
  recovery_window_in_days = var.recovery_window_days

  tags = merge(var.tags, { Name = "${var.name}-secret-${each.key}" })
}
