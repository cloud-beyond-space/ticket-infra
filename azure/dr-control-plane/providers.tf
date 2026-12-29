terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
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
  features {
    key_vault {
      # SSH 키 전용 Key Vault(main-ssh.tf): 스택을 지웠다 다시 만들 때 같은 이름을 쓰게 바로 비운다
      purge_soft_delete_on_destroy = true
    }
  }

  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}
