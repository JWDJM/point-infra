# 모듈에는 provider·backend 블록을 두지 않는다 (envs/* 에서만 선언)
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws  = { source = "hashicorp/aws", version = "~> 6.0" }
    helm = { source = "hashicorp/helm", version = "~> 3.0" }
  }
}
