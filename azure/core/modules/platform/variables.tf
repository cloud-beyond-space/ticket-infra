variable "namespace" {
  type = string
}

variable "tags" {
  type = map(string)
}

variable "resource_group_name" {
  type = string
}

variable "resource_group_id" {
  type = string
}

variable "location" {
  type = string
}

variable "aks_version" {
  type = string
}

# Free · Standard
variable "aks_sku_tier" {
  type = string
}

# 노드 풀 크기 (system · user)
variable "aks_node_pool" {
  type = map(object({
    vm_size   = string
    min_count = number
    max_count = number
    max_surge = string
    zones     = list(string)
  }))
}

# 관리형 Prometheus 수집 에이전트
variable "aks_monitor_metrics_enabled" {
  type = bool
}

variable "aks_vnet_id" {
  type = string
}

# system · user · apiserver · appgw
variable "aks_subnet_id" {
  type = map(string)
}

# Entra ID 주체의 object ID (사용자 · 그룹 · 서비스 주체)
variable "aks_admin_object_ids" {
  type = list(string)
}

# 노드가 이미지를 pull할 ACR
variable "aks_acr_id" {
  type = string
}

# AGIC가 관리할 Application Gateway
variable "aks_appgw_id" {
  type = string
}

# Application Gateway에 붙은 사용자 할당 관리 ID (edge 모듈)
variable "aks_appgw_identity_id" {
  type = string
}

variable "log_analytics_retention_days" {
  type = number
}
