terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }

  }
  backend "s3" {
    bucket       = "point-platform-tfstate-CHANGE_ME"
    key          = "shared/vpn/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true

  }
}
provider "aws" {
  region = var.aws_region
  default_tags {
    tags = local.tags
  }
}

provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}
