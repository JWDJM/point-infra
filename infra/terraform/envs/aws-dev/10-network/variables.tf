variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "state_bucket" {
  description = "Terraform state 버킷 이름 — 작업 서버의 가드레일·init 기본값 (CI 는 TF_VAR_state_bucket 으로 넣는다)"
  type        = string
}
