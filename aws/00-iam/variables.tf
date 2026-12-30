variable "import_existing" {
  description = "이 폴더의 state 가 없는데 역할, 정책, OIDC 발급자가 AWS에 이미 있으면 true로 한 번만 apply 한다. 새로 만들지 않고 이 폴더의 state로 가져온다"
  type        = bool
  default     = false
}
