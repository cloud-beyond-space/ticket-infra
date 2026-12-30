variable "import_existing" {
  description = "ECR 저장소가 AWS에 이미 있으면 true로 한 번만 apply 한다. 새로 만들지 않고 이 폴더의 state로 가져온다"
  type        = bool
  default     = false
}
