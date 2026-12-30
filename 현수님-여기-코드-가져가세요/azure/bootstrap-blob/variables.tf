variable "env" {
  type = string

  validation {
    condition     = var.env == "dev"
    error_message = "dev만 쓸 수 있다."
  }
}
