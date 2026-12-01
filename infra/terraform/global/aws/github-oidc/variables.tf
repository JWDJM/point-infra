variable "region" {
  description = "AWS 리전 (ECR 저장소가 있는 리전)"
  type        = string
  default     = "ap-northeast-2"
}

variable "github_org" {
  description = "GitHub 조직 이름. OIDC sub 는 대소문자까지 정확히 비교한다"
  type        = string
  default     = "JWDJM"
}

variable "github_org_id" {
  description = "GitHub 조직의 숫자 ID. 조회: gh api orgs/<조직> --jq .id"
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.github_org_id))
    error_message = "github_org_id 는 숫자만 쓸 수 있다."
  }
}

variable "github_repository_ids" {
  description = "레포 이름 => 숫자 ID (point-backend, point-frontend, point-infra 필수). 조회: gh api repos/<조직>/<레포> --jq .id"
  type        = map(string)

  # 값에 와일드카드 등이 섞여 신뢰 범위가 넓어지는 것을 막는다
  validation {
    condition     = alltrue([for id in values(var.github_repository_ids) : can(regex("^[0-9]+$", id))])
    error_message = "github_repository_ids 의 값은 숫자만 쓸 수 있다."
  }
}

variable "state_bucket" {
  description = "bootstrap/aws 가 만든 Terraform state 버킷 이름. plan 역할의 state 락 권한과 apply 역할의 버킷 보호에 쓴다"
  type        = string

  # 와일드카드가 섞이면 권한 범위가 다른 버킷까지 넓어진다
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.state_bucket))
    error_message = "state_bucket 은 S3 버킷 이름 형식이어야 한다."
  }
}
