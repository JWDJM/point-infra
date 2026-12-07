# 입력 변수 정의
variable "name" {
  description = "리소스 이름 접두사 (point-dr)"
  type        = string
}
variable "region" {
  description = "GCP 리전"
  type        = string
}
variable "gcp_network_id" {
  description = "standby 출력 network_id"
  type        = string
}
variable "gcp_router_name" {
  description = "standby 출력 router_name"
  type        = string
}
variable "gcp_asn" {
  description = "AWS CGW에 넣을 GCP 쪽 ASN (Router ASN 과 같아야 함)"
  type        = number
}
variable "aws_vgw_id" {
  description = "prod 10-network 출력 vgw_id"
  type        = string
}
variable "aws_asn" {
  description = "GCP BGP 피어에 넣을 AWS 쪽 ASN"
  type        = number
}
variable "tunnel_inside_cidrs" {
  description = "터널 4개의 169.254.x.x/30 대역"
  type        = list(string)
  validation {
    condition     = length(var.tunnel_inside_cidrs) == 4
    error_message = "터널 4개(vpn 연결 2개 x 터널 2개)의 /30 대역 4개가 필요하다."
  }
}
variable "labels" {
  description = "GCP 용 label"
  type        = map(string)
  default     = {}
}
variable "tags" {
  description = "AWS 용 tag"
  type        = map(string)
  default     = {}
}
