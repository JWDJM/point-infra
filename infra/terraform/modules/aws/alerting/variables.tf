variable "name" {
  description = "이름 접두사 (예: point-prod)"
  type        = string
}

variable "slack_team_id" {
  description = "Amazon Q Developer 에 승인한 Slack 워크스페이스 ID (T...). 비어 있으면 Slack 연결 없이 토픽만 만든다"
  type        = string
  default     = ""
}

variable "slack_channel_id" {
  description = "알림을 받을 Slack 채널 ID (C...). 비공개 채널이면 채널에 @Amazon Q 를 먼저 초대한다"
  type        = string
  default     = ""
}

variable "chatbot_region" {
  description = "Amazon Q Developer in chat applications 설정 API 리전 (us-east-2, us-west-2, ap-southeast-1, eu-west-1 중)"
  type        = string
  default     = "us-east-2"
}

variable "tags" {
  description = "공통 태그"
  type        = map(string)
  default     = {}
}

variable "chatbot_logging_level" {
  description = "Amazon Q 채널 설정 로그 수준 (ERROR, INFO, NONE). 로그는 CloudWatch Logs 로 간다"
  type        = string
  default     = "ERROR"
}
