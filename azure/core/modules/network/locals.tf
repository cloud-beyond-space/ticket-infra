locals {
  namespace = var.namespace
  tags      = var.tags

  resource_group_name = var.resource_group_name
  location            = var.location

  vnet = {
    name          = "main"
    address_space = ["172.16.0.0/16"]
  }

  # NAT 게이트웨이용 공용 IP (아웃바운드 출구 IP)
  pip = {
    name = "natgw"
    sku  = "StandardV2"

    allocation_method = "Static"

    zones = ["1", "2", "3"]
  }

  natgw = {
    name = "main"
    sku  = "StandardV2"

    idle_timeout_in_minutes = 4
  }

  # 서브넷이 위임(delegation)될 때 Azure가 붙이는 동작. 적어두지 않으면 plan마다 차이가 생긴다
  join_action = ["Microsoft.Network/virtualNetworks/subnets/join/action"]

  # Azure 서브넷은 가용 영역에 묶이지 않고 VNet 전체 영역에 걸친다
  #   nat        : NAT 게이트웨이로 아웃바운드. 노드 서브넷은 필수(AKS outbound_type = userAssignedNATGateway)
  #   delegation : 해당 서비스 전용 서브넷
  #
  # 172.16.0.0/27 은 GatewaySubnet(VPN Gateway). 이름 · 설정이 달라 main-vpn.tf 에서 따로 만든다
  subnet = {
    # Application Gateway v2 전용. 다른 리소스를 둘 수 없다. 기본 아웃바운드는 끄지 않는다(게이트웨이 관리 트래픽)
    appgw = {
      address_prefixes = ["172.16.1.0/24"]
      nat              = false
      private          = false
      delegation       = null
    }

    # AKS API Server VNet Integration. API 서버가 이 서브넷의 내부 IP로 노드와 통신한다
    apiserver = {
      address_prefixes = ["172.16.2.0/24"]
      nat              = false
      private          = true
      delegation       = { name = "aks-apiserver", service = "Microsoft.ContainerService/managedClusters" }
    }

    # User 노드 풀 (frontend · backend Pod)
    user = {
      address_prefixes = ["172.16.10.0/24"]
      nat              = true
      private          = true
      delegation       = null
    }

    # System 노드 풀 (CoreDNS · AGIC · Argo CD)
    system = {
      address_prefixes = ["172.16.11.0/24"]
      nat              = true
      private          = true
      delegation       = null
    }

    # Azure Database for MySQL Flexible Server (VNet Integration, 사설 IP). /28 이상이어야 한다
    mysql = {
      address_prefixes = ["172.16.20.0/28"]
      nat              = false
      private          = true
      delegation       = { name = "mysql", service = "Microsoft.DBforMySQL/flexibleServers" }
    }

    # Private Endpoint (Key Vault · Redis · Blob)
    pe = {
      address_prefixes = ["172.16.30.0/24"]
      nat              = false
      private          = true
      delegation       = null
    }

    # Azure Functions Flex Consumption VNet 통합
    func = {
      address_prefixes = ["172.16.40.0/24"]
      nat              = true
      private          = true
      delegation       = { name = "func", service = "Microsoft.App/environments" }
    }
  }

  # Private Endpoint · VNet Integration 이 쓰는 사설 DNS 영역. VNet에 연결해 Pod가 사설 IP로 이름을 푼다
  # mysql 영역 이름은 반드시 .mysql.database.azure.com 으로 끝나야 한다
  private_dns_zone = {
    key_vault = "privatelink.vaultcore.azure.net"
    redis     = "privatelink.redis.azure.net"
    blob      = "privatelink.blob.core.windows.net"
    mysql     = "${lower(var.short_name)}.private.mysql.database.azure.com"
  }

  # Site-to-Site VPN (AWS ↔ Azure). Microsoft 가이드 "VPN Gateway: AWS와 BGP로 연결"과 같은 구성
  #   Azure: VPN Gateway active-active(인스턴스 2개, 공용 IP 2개) + BGP
  #   AWS  : Customer Gateway 2개(Azure 공용 IP 하나씩) · VPN 연결 2개 · 터널 4개, 동적 라우팅(BGP)
  # 터널 안쪽 /30 대역은 AWS가 첫 번째 IP, Azure가 두 번째 IP를 BGP 주소로 쓴다(APIPA 169.254.21.0 ~ 169.254.22.255)
  vpn = {
    enabled    = var.vpn.enabled
    sku        = var.vpn.sku
    generation = var.vpn.generation
    asn        = var.vpn.asn
    aws_asn    = var.vpn.aws_asn

    subnet_prefixes = ["172.16.0.0/27"]

    pip = {
      sku               = "Standard"
      allocation_method = "Static"
      zones             = ["1", "2", "3"]
    }

    # 키 = 터널 이름. AWS 쪽 aws_vpn_connection 의 tunnel1/2_inside_cidr 를 이 값으로 맞춘다
    tunnels = {
      i0t1 = { instance = 0, inside_cidr = "169.254.21.0/30" } # AWS 연결 1 (Azure 공용 IP 0) 터널 1
      i0t2 = { instance = 0, inside_cidr = "169.254.22.0/30" } # AWS 연결 1 (Azure 공용 IP 0) 터널 2
      i1t1 = { instance = 1, inside_cidr = "169.254.21.4/30" } # AWS 연결 2 (Azure 공용 IP 1) 터널 1
      i1t2 = { instance = 1, inside_cidr = "169.254.22.4/30" } # AWS 연결 2 (Azure 공용 IP 1) 터널 2
    }
  }

  # 게이트웨이 인스턴스(0 · 1)별 Azure 쪽 BGP 주소
  vpn_apipa = {
    for i in [0, 1] : i => [
      for k, t in local.vpn.tunnels : cidrhost(t.inside_cidr, 2) if t.instance == i
    ]
  }

  # AWS 터널 바깥 IP가 들어온 터널만 연결을 만든다(AWS VPN 연결은 Azure 공용 IP가 있어야 만들 수 있다)
  vpn_connection = local.vpn.enabled ? {
    for k, ip in var.vpn_aws_tunnel_ips : k => merge(local.vpn.tunnels[k], {
      outside_ip  = ip
      aws_bgp_ip  = cidrhost(local.vpn.tunnels[k].inside_cidr, 1)
      azure_apipa = cidrhost(local.vpn.tunnels[k].inside_cidr, 2)
    })
  } : {}
}

