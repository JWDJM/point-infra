module "ecr" {
  source = "../../../modules/aws/ecr"
  name   = "point-ecr"
  # 서비스(ADR-0024) + db-migration Job + web(ADR-0015). CI 가 같은 이름으로 Artifact Registry 에도 이중 푸시 (ADR-0010)
  repositories = ["db-migration", "user-service", "point-command", "point-query", "event-service", "web"]
  tags         = local.tags
}
