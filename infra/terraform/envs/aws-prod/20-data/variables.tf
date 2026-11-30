variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "state_bucket" {
  description = "bootstrap/aws 가 만든 state 버킷 (아래 계층 output 을 읽을 때)"
  type        = string
}
