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

  # NSG 규칙의 출발지
  nsg_source = {
    node      = concat(local.subnet.user.address_prefixes, local.subnet.system.address_prefixes)
    pod       = [var.aks_pod_cidr]
    apiserver = local.subnet.apiserver.address_prefixes
    appgw     = local.subnet.appgw.address_prefixes
    mysql     = local.subnet.mysql.address_prefixes
    func      = local.subnet.func.address_prefixes
    aws       = var.vpn.enabled ? var.vpn.aws_cidrs : []
  }

  # 모든 NSG에 넣는 규칙. Azure 기본 규칙 AllowVnetInBound 는 VNet 전체와 VPN 너머 AWS까지 허용하므로 deny-all 로 덮는다
  # 상태 확인(168.63.129.16)도 함께 막히므로 AzureLoadBalancer 를 먼저 허용한다
  nsg_common_rule = {
    allow-azure-lb = { priority = 4000, access = "Allow", protocol = "*", sources = ["AzureLoadBalancer"], ports = ["*"] }
    deny-all       = { priority = 4096, access = "Deny", protocol = "*", sources = ["*"], ports = ["*"] }
  }

  # 노드 서브넷(user · system) 공통. Pod가 VNet으로 나갈 때는 노드 IP로 바뀌고, 클러스터 안에서는 Pod IP를 그대로 쓴다
  nsg_node_rule = {
    allow-node = { priority = 100, access = "Allow", protocol = "*", sources = local.nsg_source.node, ports = ["*"] }
    allow-pod  = { priority = 110, access = "Allow", protocol = "*", sources = local.nsg_source.pod, ports = ["*"] }
    # kubelet(10250) 말고도 admission webhook · metrics-server 를 부른다. 포트가 애드온마다 달라 TCP 전체를 연다
    allow-apiserver = { priority = 120, access = "Allow", protocol = "Tcp", sources = local.nsg_source.apiserver, ports = ["*"] }
    # EKS → AKS 교차 감시(backend 내부 LB). AKS가 만드는 LB는 모든 노드 풀에 트래픽을 나눠 보내므로 system 에도 연다
    allow-aws-monitor = { priority = 140, access = "Allow", protocol = "Tcp", sources = local.nsg_source.aws, ports = ["8080"] }
  }

  # NSG를 붙일 서브넷과 들어오는 방향 규칙. 키는 subnet 의 키와 같아야 한다
  nsg_rule = {
    # 장애 전환 뒤에는 사용자가 게이트웨이로 직접 들어오므로 80 · 443 은 모두에게 연다
    appgw = merge(local.nsg_common_rule, {
      allow-web             = { priority = 100, access = "Allow", protocol = "Tcp", sources = ["*"], ports = ["80", "443"] }
      allow-gateway-manager = { priority = 110, access = "Allow", protocol = "Tcp", sources = ["GatewayManager"], ports = ["65200-65535"] } # v2 필수
    })

    user = merge(local.nsg_common_rule, local.nsg_node_rule, {
      allow-appgw = { priority = 130, access = "Allow", protocol = "Tcp", sources = local.nsg_source.appgw, ports = ["8080"] } # frontend · backend Pod
    })

    system = merge(local.nsg_common_rule, local.nsg_node_rule)

    mysql = merge(local.nsg_common_rule, {
      allow-self = { priority = 100, access = "Allow", protocol = "*", sources = local.nsg_source.mysql, ports = ["*"] } # HA 를 켰을 때 주 · 대기 서버 사이
      allow-node = { priority = 110, access = "Allow", protocol = "Tcp", sources = local.nsg_source.node, ports = ["3306"] }
      allow-func = { priority = 120, access = "Allow", protocol = "Tcp", sources = local.nsg_source.func, ports = ["3306"] } # 장애 전환 함수(복제 해제)
      allow-aws  = { priority = 130, access = "Allow", protocol = "Tcp", sources = local.nsg_source.aws, ports = ["3306"] }  # 복귀 때 RDS의 역방향 복제, EKS 도구 Pod의 연결 확인
    })

    # main-subnet.tf 의 private_endpoint_network_policies 를 켜야 Private Endpoint에 적용된다
    pe = merge(local.nsg_common_rule, {
      allow-node = { priority = 100, access = "Allow", protocol = "Tcp", sources = local.nsg_source.node, ports = ["443", "10000"] } # Key Vault · Blob 443, Redis 10000
      allow-func = { priority = 110, access = "Allow", protocol = "Tcp", sources = local.nsg_source.func, ports = ["443"] }
    })
  }

  # Private Endpoint · VNet Integration 이 쓰는 사설 DNS 영역. VNet에 연결해 Pod가 사설 IP로 이름을 푼다
  # mysql 영역 이름은 반드시 .mysql.database.azure.com 으로 끝나야 한다
  private_dns_zone = {
    key_vault = "privatelink.vaultcore.azure.net"
    redis     = "privatelink.redis.azure.net"
    blob      = "privatelink.blob.core.windows.net"
    mysql     = "${lower(var.short_name)}.private.mysql.database.azure.com"
  }

  # DNS Private Resolver (인바운드 엔드포인트만). AWS가 VPN 너머로 위 사설 DNS 영역 중 MySQL 이름을 풀 때 쓴다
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

  # AWS Route 53 Resolver 가 인바운드 엔드포인트로 전달해야 하는 영역(공용 이름 기준)
  dns_resolver_forward_zones = [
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

    # Point-to-Site (팀원 PC → VNet). Site-to-Site 와 같은 게이트웨이를 쓴다
    #   인증: Microsoft Entra ID. Entra ID 인증은 OpenVPN 만 지원한다
    #   audience: Microsoft가 등록해 둔 Azure VPN 클라이언트 앱. 테넌트에 따로 등록 · 동의할 것이 없다
    #   접속한 PC는 VNet 까지만 닿는다. BGP를 쓰지 않아 VPN 너머 AWS 대역은 PC에 전달되지 않는다
    p2s = {
      enabled       = var.vpn.enabled && var.vpn_p2s.enabled
      address_space = var.vpn_p2s.address_space

      protocols  = ["OpenVPN"]
      auth_types = ["AAD"]

      aad_audience = "c632b3df-fb67-4d84-bdcf-b95ad541b5c8"
      aad_tenant   = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/"
      aad_issuer   = "https://sts.windows.net/${data.azurerm_client_config.current.tenant_id}/"
    }
  }

  # AWS 터널 바깥 IP가 들어온 터널만 연결을 만든다(AWS VPN 연결은 Azure 공용 IP가 있어야 만들 수 있다)
  vpn_connection = local.vpn.enabled ? {
    for k, ip in var.vpn_aws_tunnel_ips : k => { outside_ip = ip }
  } : {}
}

