# 모듈에는 provider-backend 블록을 두지 않는다 (envs/* 에서만 선언)
terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 6.0" }
  }
}
