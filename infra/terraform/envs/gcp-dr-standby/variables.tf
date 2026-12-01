variable "project_id" { type = string }
variable "region" {
  type    = string
  default = "asia-northeast3" # 서울
}

variable "github_org_id" {
  description = "GitHub 조직(JWDJM)의 숫자 ID. WIF 조건에 쓴다. 조회: gh api orgs/JWDJM --jq .id"
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.github_org_id))
    error_message = "github_org_id 는 숫자만 쓸 수 있다."
  }
}

variable "github_repository_ids" {
  description = "레포 이름 => 숫자 ID (point-backend, point-frontend 필수). global/aws/github-oidc 와 같은 값. 조회: gh api repos/JWDJM/<레포> --jq .id"
  type        = map(string)

  # 숫자가 아닌 값이 섞여 CEL 조건이 깨지거나 범위가 넓어지는 것을 막는다
  validation {
    condition     = alltrue([for id in values(var.github_repository_ids) : can(regex("^[0-9]+$", id))])
    error_message = "github_repository_ids 의 값은 숫자만 쓸 수 있다."
  }

  validation {
    condition     = alltrue([for r in ["point-backend", "point-frontend"] : contains(keys(var.github_repository_ids), r)])
    error_message = "github_repository_ids 에 point-backend, point-frontend 가 있어야 한다."
  }
}
