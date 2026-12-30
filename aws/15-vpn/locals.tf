locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  account_id = data.aws_caller_identity.current.account_id

  # 10-network, 20-data에서 온 값
  vpc_id      = data.terraform_remote_state.network.outputs.vpc["main"].id
  rtb_app_id  = data.terraform_remote_state.network.outputs.rtb["app"].id
  rtb_data_id = data.terraform_remote_state.network.outputs.rtb["data"].id
  db_sg_id    = data.terraform_remote_state.data_layer.outputs.db["main"].security_group_id

  # Azure 쪽 값 (구성도: 고객 VNet 172.16.0.0/16)
  azure = {
    vnet_cidr = "172.16.0.0/16"

    vpn_gateway_ip = var.azure_vpn_gateway_ip

    mysql_subnet_cidr = "172.16.20.0/28" # MySQL 위임 서브넷. 복제 계정이 RDS 3306으로 접속한다
  }

  vgw = {
    name            = "main"
    amazon_side_asn = 64512
  }

  cgw = {
    name    = "azure"
    bgp_asn = 65515 # 정적 경로만 쓰므로 실제 BGP에는 쓰이지 않는다. Azure VPN Gateway의 기본 ASN
    type    = "ipsec.1"
  }

  # 연결 하나에 터널 2개가 생긴다 (구성도: Site-to-Site VPN 터널 2개)
  vpn = {
    name               = "azure"
    type               = "ipsec.1"
    static_routes_only = true # Azure VPN Gateway 기본(액티브-스탠바이, 공인 IP 1개) 구성에 맞춘 정적 경로
  }

  # 터널 감시. 알림 주제는 40-observability 가 만드는 ticket-alarm-ops (이름 규칙으로 ARN을 만든다)
  sns_alert_arn = "arn:aws:sns:${local.region}:${local.account_id}:ticket-alarm-ops"

  alarm = {
    period              = 60
    evaluation_periods  = 3 # 3분 연속
    datapoints_to_alarm = 3 # 3분 연속 끊기면 알림
  }
}
