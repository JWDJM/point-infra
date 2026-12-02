# ECR 리포지토리 (ADR-0024 서비스 + db-migration + web): 이미지 스캔, 불변 태그, 수명주기 정책
# dev·prod 공용 (global/aws/ecr) — dev 에서 검증한 같은 이미지 태그를 prod 에 배포한다 (ADR-0023)
resource "aws_ecr_repository" "this" {
  for_each = var.repositories

  name                 = each.value
  image_tag_mutability = "IMMUTABLE" # 같은 태그 덮어쓰기 금지
  force_delete         = var.force_delete

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
  }

  tags = merge(var.tags, { Name = "${var.name}-${each.value}" })
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each   = aws_ecr_repository.this
  repository = each.value.name

  # 태그로 환경 구분 (#126): main 빌드 dev-sha-<커밋>, prod 승격 시 같은 이미지에 prod-sha-<커밋> 추가
  # 우선순위가 높은 규칙(1)에 걸린 이미지는 낮은 규칙(2)이 만료시키지 못한다 → prod 이미지는 dev 빌드가 쌓여도 밀려나지 않는다
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "keep last ${var.keep_prod} prod images (rollback)"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = [var.prod_tag_prefix]
          countType     = "imageCountMoreThan"
          countNumber   = var.keep_prod
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "keep last ${var.keep_last} images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.keep_last
        }
        action = { type = "expire" }
      }
    ]
  })
}
