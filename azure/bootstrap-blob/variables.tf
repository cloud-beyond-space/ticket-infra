variable "env" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.env)
    error_message = "dev 또는 prod만 쓸 수 있다."
  }
}
