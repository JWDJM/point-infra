terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 6.0" }
    helm   = { source = "hashicorp/helm", version = "~> 3.0" }
  }
  # AWS 장애 중에도 접근 가능해야 하므로 GCS (ADR-0010)
  backend "gcs" {
    bucket = "point-platform-tfstate-dr-CHANGE_ME"
    prefix = "envs/gcp-dr-compute"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

data "google_client_config" "this" {} # 지금 terraform 을 실행하는 신원의 access token

provider "helm" {
  kubernetes = {
    host  = "https://${module.gke.dns_endpoint}"
    token = data.google_client_config.this.access_token
  }
}
