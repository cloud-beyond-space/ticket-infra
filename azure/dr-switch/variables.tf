variable "env" {
  description = "환경 이름(dev · prod). 이름과 state key에 들어간다"
  type        = string
  default     = "dev"
}

variable "initial_switch" {
  description = "처음 만들 때 스위치 파일 내용. 이후 값은 az 명령으로 바꾸고 Terraform은 내용을 덮어쓰지 않는다"
  type        = string
  default     = "ALLOW"

  validation {
    condition     = contains(["ALLOW", "DENY"], var.initial_switch)
    error_message = "ALLOW 또는 DENY"
  }
}
