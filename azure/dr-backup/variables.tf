variable "env" {
  description = "환경 이름(dev · prod). 이름과 state key에 들어간다"
  type        = string
  default     = "dev"
}

variable "eks_oidc_issuer_url" {
  description = "EKS OIDC 발급자 주소. aws eks describe-cluster --name <클러스터> --query cluster.identity.oidc.issuer --output text"
  type        = string

  validation {
    condition     = can(regex("^https://oidc\\.eks\\.[a-z0-9-]+\\.amazonaws\\.com/id/[A-Z0-9]+$", var.eks_oidc_issuer_url))
    error_message = "https://oidc.eks.<리전>.amazonaws.com/id/<ID> 형식"
  }
}

variable "allowed_ips" {
  description = "스토리지에 접근할 공인 IP(CIDR 가능). EKS NAT 게이트웨이 EIP(덤프 업로드). 운영자 PC는 필요할 때만 az 로 잠깐 연다"
  type        = list(string)

  validation {
    condition     = length(var.allowed_ips) > 0 && alltrue([for ip in var.allowed_ips : can(cidrhost(strcontains(ip, "/") ? ip : "${ip}/32", 0))])
    error_message = "IPv4 주소 또는 CIDR 목록(예시 값 <NAT EIP> 를 실제 값으로 바꾼다)"
  }
}

variable "retention" {
  description = "보관 일수. 15분 덤프(15m/)와 하루 1개(daily/)"
  type = object({
    every_15m_days = optional(number, 2)
    daily_days     = optional(number, 7)
    soft_delete    = optional(number, 7) # 지워도 이 기간 동안 되살릴 수 있다
  })
  default = {}
}
