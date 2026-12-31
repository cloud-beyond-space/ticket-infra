# Azure 쪽 로컬 네트워크 게이트웨이와 연결을 만들 때 쓰는 값. 화면에 찍히지 않는다. 볼 때는 terraform output -json vpn
output "vpn" {
  value = {
    (local.vpn.name) = {
      id              = aws_vpn_connection.azure.id
      tunnel1_address = aws_vpn_connection.azure.tunnel1_address
      tunnel2_address = aws_vpn_connection.azure.tunnel2_address
    }
  }

  sensitive = true
}

# 사전 공유 키. 화면에 찍히지 않는다. 필요할 때만 꺼낸다
#   terraform output -raw vpn_tunnel1_preshared_key
output "vpn_tunnel1_preshared_key" {
  value     = aws_vpn_connection.azure.tunnel1_preshared_key
  sensitive = true
}

output "vpn_tunnel2_preshared_key" {
  value     = aws_vpn_connection.azure.tunnel2_preshared_key
  sensitive = true
}

output "vgw" {
  value = {
    (local.vgw.name) = { id = aws_vpn_gateway.this.id }
  }
}
