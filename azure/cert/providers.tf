terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    acme = {
      source  = "vancluever/acme"
      version = "~> 2.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # ACME 계정 키 · 인증서 개인 키가 state에 들어간다. state 저장소(비공개 · Entra ID 인증)에 둔다
  backend "azurerm" {
    resource_group_name  = "OverTheUniverse-TicketService-rg-tfstate"
    storage_account_name = "ticketstatestorage"
    container_name       = "tfstate"
    key                  = "aks/cert/terraform.tfstate"
  }
}

provider "azurerm" {
  features {}
  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}

# Let's Encrypt (ACME). 시험할 때는 locals.tf 의 tls_cert.acme_server_url 을 스테이징 주소로 바꾼다
provider "acme" {
  server_url = local.tls_cert.acme_server_url
}
