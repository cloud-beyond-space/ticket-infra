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

  # core 와 같은 state 저장소. key는 env.{env}.backend.hcl 에서 지정한다
  backend "azurerm" {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
  }
}

provider "azurerm" {
  features {}

  # 공유 키를 끄므로 Blob 업로드도 Entra ID(az login)로 한다
  storage_use_azuread = true

  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}
