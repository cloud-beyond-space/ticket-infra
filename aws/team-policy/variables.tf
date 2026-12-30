# 저장소가 공개라 실제 이름은 코드에 적지 않고 terraform.tfvars에만 넣는다
variable "protected_roles" {
  description = "Terraform으로 건드리지 못하게 막는 IAM 역할 이름 목록. 끝에 *를 쓸 수 있다"
  type        = list(string)

  validation {
    condition     = contains(var.protected_roles, "terraform-apply")
    error_message = "terraform-apply는 반드시 넣는다."
  }
}

variable "audit_bucket_prefix" {
  description = "감사 로그 버킷 이름에서 뒤의 -<계정 ID>를 뺀 부분"
  type        = string
}
