terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # core · dr-switch 와 같은 state 저장소. key는 env.{env}.backend.hcl 에서 지정한다
  backend "azurerm" {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
  }
}

provider "azurerm" {
  features {}

  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}
