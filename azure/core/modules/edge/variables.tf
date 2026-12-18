variable "namespace" {
  type = string
}

variable "tags" {
  type = map(string)
}

variable "resource_group_name" {
  type = string
}

variable "location" {
  type = string
}

variable "subnet_id" {
  type = string
}

# sku         : Standard_v2 · WAF_v2
# min_capacity: 자동 확장 최소 인스턴스(0이면 트래픽이 없을 때 고정 요금만)
variable "appgw" {
  type = object({
    sku          = string
    min_capacity = number
    max_capacity = number
    zones        = list(string)
  })
}
