variable "aws_region" {
  type        = string
  description = "AWS 리전"
  default     = "ap-northeast-2"
}
variable "gcp_project_id" {
  type        = string
  description = "GCP project id"
}
variable "gcp_region" {
  type        = string
  description = "gcp 리전"
  default     = "asia-northeast3"
}
variable "state_bucket" {
  type        = string
  description = "AWS State bucket, prod network 읽기용도"
}
variable "gcp_state_bucket" {
  type        = string
  description = "gcp state bucket, standby 읽기용도"
}
