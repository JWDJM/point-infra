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

variable "github_org" {
  description = "GitHub 조직 이름. Terraform CI 의 OIDC sub 에 쓴다 (global/aws/github-oidc 와 같은 값)"
  type        = string
  default     = "JWDJM"
}

variable "github_repository_ids" {
  description = "레포 이름 => 숫자 ID (point-backend, point-frontend, point-infra 필수). global/aws/github-oidc·GitHub Variable TF_GITHUB_REPOSITORY_IDS 와 같은 값. 조회: gh api repos/JWDJM/<레포> --jq .id"
  type        = map(string)

  # 숫자가 아닌 값이 섞여 CEL 조건이 깨지거나 범위가 넓어지는 것을 막는다
  validation {
    condition     = alltrue([for id in values(var.github_repository_ids) : can(regex("^[0-9]+$", id))])
    error_message = "github_repository_ids 의 값은 숫자만 쓸 수 있다."
  }

  validation {
    condition     = alltrue([for r in ["point-backend", "point-frontend", "point-infra"] : contains(keys(var.github_repository_ids), r)])
    error_message = "github_repository_ids 에 point-backend, point-frontend, point-infra 가 있어야 한다 (point-infra 는 Terraform CI, #147)."
  }
}

variable "gcp_state_bucket" {
  description = "GCP Terraform state 버킷 이름 (bootstrap/gcp 가 만든 것, -backend-config 의 bucket 과 같은 값). Terraform CI SA 에 state 권한을 줄 때 쓴다 (#147)"
  type        = string
}

variable "dr_domain" {
  description = "DR 이 받을 도메인 = prod 주소 (ADR-0016 DNS 전환과 같은 이름)"
  type        = string
  default     = "alliwant.store"
}

variable "dr_alert_emails" {
  description = "DR 판정 알림(Cloud Monitoring)을 받을 이메일 목록 (#303). public 레포라 코드에 쓰지 않는다 — GitHub Variables DR_ALERT_EMAILS(JSON 목록)로 주입"
  type        = list(string)
  default     = []
  sensitive   = true
}

variable "dr_alert_slack_channel" {
  description = "DR 판정 알림(Cloud Monitoring)을 보낼 Slack 채널 이름 (#303)"
  type        = string
  default     = "#point-alert"
}

variable "dr_alert_slack_token" {
  description = "DR 알림용 Slack 앱 봇 토큰 (chat:write). GitHub Secrets DR_SLACK_BOT_TOKEN 으로 주입, 비어 있으면 Slack 채널을 만들지 않는다 (#303)"
  type        = string
  default     = ""
  sensitive   = true
}
