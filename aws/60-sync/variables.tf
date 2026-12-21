variable "azure_key_vault_name" {
  description = "Azure Key Vault 이름 (주소의 <이름>.vault.azure.net 부분)"
  type        = string
}

variable "azure_key_vault_private_ip" {
  description = "Key Vault Private Endpoint의 사설 IP (172.16.30.0/24 안)"
  type        = string
}

variable "azure_storage_account_name" {
  description = "Azure Storage 계정 이름 (주소의 <이름>.blob.core.windows.net 부분)"
  type        = string
}

variable "azure_blob_private_ip" {
  description = "Blob Private Endpoint의 사설 IP (172.16.30.0/24 안)"
  type        = string
}

variable "azure_blob_container" {
  description = "파일을 넣을 Blob 컨테이너 이름"
  type        = string
  default     = "files"
}
