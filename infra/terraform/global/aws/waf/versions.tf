# global/aws/waf: 환경별 리전 WAF Web ACL + Gateway ALB 연결 + 로그 (dev·prod, #209)
# global/aws/dns 처럼 30-cluster 뒤에 생기는 Gateway ALB 를 태그로 찾으므로, CI 에서 맨 뒤에 apply 한다
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # bucket 은 bootstrap/aws 가 만든 이름 (init 때 -backend-config="bucket=..." 으로 덮어쓸 수 있다)
  backend "s3" {
    bucket       = "point-platform-tfstate-CHANGE_ME"
    key          = "aws/global/waf/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true # S3 네이티브 락 (DynamoDB 불필요)
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = local.tags }
}
