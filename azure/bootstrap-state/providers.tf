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
}

provider "azurerm" {
  features {}
  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}

# Let's Encrypt (ACME). 시험할 때는 locals.tf 의 tls_cert.acme_server_url 을 스테이징 주소로 바꾼다
provider "acme" {
  server_url = local.tls_cert.acme_server_url
}
