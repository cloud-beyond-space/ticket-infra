terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }

  backend "azurerm" {
    resource_group_name = "tf-core-gallery-rg-tfstate"
    # storage_account_name = "tfcoregallerytf{UNIQUE-SUFFIX}"
    storage_account_name = "tfcoregallerytfkdt12"
    container_name       = "tfstate"
    key                  = "global/terraform.tfstate"
  }
}

provider "azurerm" {
  features {}
  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}

provider "azuread" {}
