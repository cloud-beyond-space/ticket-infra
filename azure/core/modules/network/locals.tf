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
  # 172.16.3.0/28 은 DNS Private Resolver 인바운드 엔드포인트. 켜고 끌 수 있어 main-dns-resolver.tf 에서 따로 만든다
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

  # DNS Private Resolver (인바운드 엔드포인트만). AWS가 VPN 너머로 위 사설 DNS 영역의 이름을 풀 때 쓴다
  # 서브넷은 /28 ~ /24 전용 서브넷이어야 하고 Microsoft.Network/dnsResolvers 에 위임한다
  dns_resolver = {
    enabled = var.dns_resolver.enabled
    name    = "main"

    subnet = {
      name             = "dnsresolver"
      address_prefixes = ["172.16.3.0/28"]
      delegation       = { name = "dns-resolver", service = "Microsoft.Network/dnsResolvers" }
    }

    # AWS Route 53 Resolver 전달 규칙에 적는 IP라 고정한다(엔드포인트를 다시 만들어도 같은 IP)
    # Azure가 서브넷의 앞 4개(.0 ~ .3)를 예약하므로 .4 가 쓸 수 있는 첫 주소다
    private_ip_allocation_method = "Static"
    private_ip_address           = "172.16.3.4"
  }

  # AWS Route 53 Resolver 가 인바운드 엔드포인트로 전달해야 하는 영역(공용 이름 기준. privatelink CNAME 은 Azure 안에서 풀린다)
  dns_resolver_forward_zones = [
    "vault.azure.net",
    "vaultcore.azure.net",
    "blob.core.windows.net",
    "mysql.database.azure.com",
  ]

  # Site-to-Site VPN (AWS ↔ Azure). 정적 경로 · IKEv2
  #   Azure: VPN Gateway active-standby(공용 IP 1개), BGP 없음. 로컬 네트워크 게이트웨이 · 연결을 AWS 터널마다 하나씩
  #   AWS  : Customer Gateway 1개(Azure 공용 IP) · VPN 연결 1개 · 터널 2개, 정적 경로(대상 = VNet 대역)
  vpn = {
    enabled    = var.vpn.enabled
    sku        = var.vpn.sku
    generation = var.vpn.generation
    aws_cidrs  = var.vpn.aws_cidrs

    subnet_prefixes = ["172.16.0.0/27"]

    pip = {
      sku               = "Standard"
      allocation_method = "Static"
      zones             = ["1", "2", "3"]
    }

    # 터널 이름. infra_vpn_aws_tunnel_ips · infra_vpn_shared_keys 의 키
    tunnels = ["t1", "t2"]
  }

  # AWS 터널 바깥 IP가 들어온 터널만 연결을 만든다(AWS VPN 연결은 Azure 공용 IP가 있어야 만들 수 있다)
  vpn_connection = local.vpn.enabled ? {
    for k, ip in var.vpn_aws_tunnel_ips : k => { outside_ip = ip }
  } : {}
}

