variable "namespace" {
  type = string
}

variable "short_name" {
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

variable "func_subnet_id" {
  type = string
}

# 배포 패키지 · 함수 런타임 상태를 둘 Storage (data 모듈)
variable "storage" {
  type = object({
    id            = string
    name          = string
    blob_endpoint = string
  })
}

variable "func" {
  type = object({
    maximum_instance_count = number
    instance_memory_in_mb  = number
  })
}
