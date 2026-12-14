# 같은 환경(prod)의 아래 계층 output 을 읽는다. AWS 계층끼리만 — GCP DR 은 AWS state 를 읽지 않는다 (ADR-0010)
data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "aws/prod/network/terraform.tfstate"
    region = var.region
  }
}
data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "aws/prod/data/terraform.tfstate"
    region = var.region
  }
}

# Route 53 헬스체크 IP 대역 (AWS 관리형 prefix list, 17개 대역 — SG 규칙 한도에 대역 수만큼 센다). ADR-0030, #508
data "aws_ec2_managed_prefix_list" "route53_healthchecks" {
  name = "com.amazonaws.${data.aws_region.current.region}.route53-healthchecks"
}

data "aws_region" "current" {}
