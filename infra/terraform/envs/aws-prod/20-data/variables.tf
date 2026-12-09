variable "region" {
  description = "AWS 리전"
  type        = string
  default     = "ap-northeast-2"
}

variable "state_bucket" {
  description = "bootstrap/aws 가 만든 state 버킷 (아래 계층 output 을 읽을 때)"
  type        = string
}

variable "slack_team_id" {
  description = "Amazon Q Developer in chat applications 에 승인한 Slack 워크스페이스 ID. CI 는 Variables SLACK_TEAM_ID 로 넣는다"
  type        = string
  default     = ""
}

variable "slack_channel_ids" {
  description = "환경별 알림 Slack 채널 ID (예: {\"prod\":\"C...\",\"dev\":\"C...\"}). CI 는 Variables SLACK_ALERT_CHANNEL_IDS(JSON) 로 넣는다. 이 환경 키가 없으면 Slack 연결 안 함"
  type        = map(string)
  default     = {}
}
