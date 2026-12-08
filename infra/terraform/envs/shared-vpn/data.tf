data "terraform_remote_state" "aws_network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "aws/prod/network/terraform.tfstate"
    region = var.aws_region
  }
}

data "terraform_remote_state" "gcp_standby" {
  backend = "gcs"
  config = {
    bucket = var.gcp_state_bucket
    prefix = "envs/gcp-dr-standby"
  }
}
