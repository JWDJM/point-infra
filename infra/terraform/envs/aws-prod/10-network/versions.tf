# envs/aws-prod/10-network: VPC, 서브넷, NAT, S3 엔드포인트 — 거의 바뀌지 않고 모두가 의존한다
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # bucket 은 bootstrap/aws 가 만든 이름 (init 때 -backend-config="bucket=..." 으로 덮어쓸 수 있다)
  # key 에 환경 이름이 들어간다 → dev 와 prod 의 state 가 섞이지 않는다 (ADR-0023)
  backend "s3" {
    bucket       = "point-platform-tfstate-CHANGE_ME"
    key          = "aws/prod/network/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true # S3 네이티브 락 (DynamoDB 불필요)
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = local.tags }
}
