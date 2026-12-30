variable "jira_webhook_url" {
  description = "경보를 Jira 이슈로 만드는 Jira Automation 웹훅 주소. 주소 끝에 /비밀값 을 붙인다. 비밀 값이므로 코드에 적지 않고 terraform.tfvars에만 넣는다. 비워 두면 Jira로 보내지 않는다"
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.jira_webhook_url == null || can(regex("^https://", var.jira_webhook_url))
    error_message = "https:// 로 시작하는 주소를 넣는다."
  }
}
variable "alert_emails" {
  description = "서울 경보와 RDS 이벤트 알림을 받을 이메일 목록. 저장소가 공개이므로 코드에 적지 않고 terraform.tfvars에만 넣는다. apply 뒤 각 주소로 온 확인 메일의 링크를 눌러야 한다. 비워 두면 구독을 만들지 않는다"
  type        = list(string)
  default     = []
}
variable "ses_email" {
  description = "SES에서 보내는 사람으로 인증할 이메일. 저장소가 공개이므로 코드에 적지 않고 terraform.tfvars에만 넣는다. apply 뒤 인증 메일의 링크를 눌러야 한다"
  type        = string
}