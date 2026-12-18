terraform {
  required_version = ">= 1.17.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    helm = {
      source  = "hashicorp/helm"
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
  subscription_id = "253d5695-ca9f-4fd2-9605-e6a4f2330993" # KDT13
}

# core가 생성한 클러스터에 접속한다. 로컬 계정이 꺼져 있으므로 인증 토큰은 실행할 때마다 kubelogin으로 발급한다
#   --login azurecli: az login(로컬) 또는 azure/login(GitHub Actions OIDC)의 세션을 그대로 사용한다
provider "helm" {
  kubernetes = {
    host                   = data.azurerm_kubernetes_cluster.this.kube_config[0].host
    cluster_ca_certificate = base64decode(data.azurerm_kubernetes_cluster.this.kube_config[0].cluster_ca_certificate)

    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "kubelogin"
      args        = ["get-token", "--login", "azurecli", "--server-id", local.aks.server_id]
    }
  }
}
