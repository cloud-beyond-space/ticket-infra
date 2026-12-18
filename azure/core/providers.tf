terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }

  backend "azurerm" {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
    # key는 env.{env}.backend.hcl 에서 지정한다
  }
}

provider "azurerm" {
  features {}

  # Storage 공유 키를 끄므로(shared_access_key_enabled = false) 데이터 평면도 Entra ID로 접근한다
  storage_use_azuread = true

  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}
