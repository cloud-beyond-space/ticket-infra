# DNS-01 검증 방식. 설명은 locals.tf 의 tls_cert 참고
#   exec    : 사람이 Route 53에 TXT를 넣는다(로컬에서 apply할 때의 기본값)
#   route53 : AWS 자격 증명으로 TXT를 직접 넣는다(갱신 워크플로가 이 값으로 돈다)
variable "dns_provider" {
  type    = string
  default = "exec"

  validation {
    condition     = contains(["exec", "route53"], var.dns_provider)
    error_message = "dns_provider 는 exec 또는 route53 이어야 한다."
  }
}
