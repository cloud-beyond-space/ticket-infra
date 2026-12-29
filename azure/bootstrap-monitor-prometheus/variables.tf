variable "env" {
  type = string
}

# 경보 메일을 받을 주소
variable "alert_emails" {
  type    = list(string)
  default = []
}

# Jira 이슈를 만들 계정. 토큰은 파일에 적지 않고 환경 변수로 넘긴다
#   $env:TF_VAR_jira_api_token = "<토큰>"   (PowerShell)
variable "jira_email" {
  type = string
}

variable "jira_api_token" {
  type      = string
  sensitive = true
}
