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

# system · user · apiserver
variable "aks_subnet_id" {
  type = map(string)
}

# WAF 로그를 보낼 Application Gateway (edge 모듈)
variable "aks_appgw_id" {
  type = string
}

# 게이트웨이가 WAF_v2인지. 켜면 WAF 로그를 Log Analytics로 보낸다
variable "appgw_waf_enabled" {
  type    = bool
  default = false
}

variable "log_analytics_retention_days" {
  type = number
}

# Pod 대역(Azure CNI Overlay). network 모듈의 NSG와 같은 값을 쓴다
variable "aks_pod_cidr" {
  type = string
}

# 붙일 관리 ID (global이 만든다). 키: aks_cluster · aks_kubelet · agic
variable "identity" {
  type = map(object({
    id           = string
    client_id    = string
    principal_id = string
  }))
}
