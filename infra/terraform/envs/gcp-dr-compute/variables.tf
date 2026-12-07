variable "project_id" { type = string }
variable "region" {
  type    = string
  default = "asia-northeast3"
}
variable "git_repo_url" {
  type    = string
  default = "https://github.com/JWDJM/point-infra.git"
}
variable "gcp_state_bucket" {
  type        = string
  description = "GCP state bucket 이름 (point-platform-dr-CHANGE_ME)"
}
