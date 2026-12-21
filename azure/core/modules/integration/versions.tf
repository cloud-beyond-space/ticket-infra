terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    # 함수 → AWS 인증용 Entra 앱 등록(main-aws-federation.tf)
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }
}
