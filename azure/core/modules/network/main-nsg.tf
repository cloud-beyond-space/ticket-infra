# 서브넷 NSG. 규칙은 locals.tf 의 nsg_rule 참고
# 들어오는 방향만 제한한다. 나가는 방향은 Azure 기본 규칙(허용)을 그대로 쓴다
#   AKS · App Gateway · MySQL 은 관리용으로 인터넷 · Azure 서비스에 나가야 해서 막으면 만들어지지 않거나 고장 난다
# GatewaySubnet 에는 붙이지 않는다. Azure가 지원하지 않는다
#
# 보안 검사 예외: App Gateway 서브넷의 80 · 443 은 장애 전환 뒤 사용자가 직접 들어오는 입구라 모두에게 연다
#trivy:ignore:AZU-0047
resource "azurerm_network_security_group" "this" {
  for_each = local.nsg_rule

  name                = "${local.namespace}-nsg-${each.key}"
  resource_group_name = local.resource_group_name
  location            = local.location

  # 출발지가 비면(VPN을 끈 경우) 규칙을 만들지 않는다
  dynamic "security_rule" {
    for_each = { for k, v in each.value : k => v if length(v.sources) > 0 }

    content {
      name      = security_rule.key
      priority  = security_rule.value.priority
      direction = "Inbound"
      access    = security_rule.value.access
      protocol  = security_rule.value.protocol

      # 서비스 태그 · "*" 는 단수 속성에만 쓸 수 있다
      source_address_prefix   = length(security_rule.value.sources) == 1 ? security_rule.value.sources[0] : null
      source_address_prefixes = length(security_rule.value.sources) == 1 ? null : security_rule.value.sources
      source_port_range       = "*"

      # 이 NSG는 서브넷 하나에만 붙으므로 목적지는 좁히지 않는다. Pod IP(오버레이)로 오는 트래픽도 같은 규칙을 탄다
      destination_address_prefix = "*"
      destination_port_range     = length(security_rule.value.ports) == 1 ? security_rule.value.ports[0] : null
      destination_port_ranges    = length(security_rule.value.ports) == 1 ? null : security_rule.value.ports
    }
  }

  tags = merge(local.tags, {
    Name = "${local.namespace}-nsg-${each.key}"
  })
}

resource "azurerm_subnet_network_security_group_association" "this" {
  for_each = local.nsg_rule

  subnet_id                 = azurerm_subnet.this[each.key].id
  network_security_group_id = azurerm_network_security_group.this[each.key].id
}
