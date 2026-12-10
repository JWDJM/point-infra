# global/aws/dns: alliwant.store 의 Route 53 zone 과 환경별 주소 레코드 (dev·prod 공용, #150)
# 도메인 등록은 가비아. 이 zone 의 NS 4개를 가비아 네임서버 설정에 수동으로 넣는다
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  # bucket 은 bootstrap/aws 가 만든 이름 (init 때 -backend-config="bucket=..." 으로 덮어쓸 수 있다)
  backend "s3" {
    bucket       = "point-platform-tfstate-CHANGE_ME"
    key          = "aws/global/dns/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true # S3 네이티브 락 (DynamoDB 불필요)
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = local.tags }
}

# Route 53 DNSSEC 의 KMS 키와 쿼리 로그 그룹은 us-east-1 에만 둘 수 있다 (Route 53 요구 사항, #330)
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
  default_tags { tags = local.tags }
}
