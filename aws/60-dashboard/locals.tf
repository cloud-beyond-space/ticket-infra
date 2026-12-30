locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  # ALB 는 AWS Load Balancer Controller 가 만든다. 태그로 찾는다 (40-observability 와 같은 방식)
  alb_tags = {
    "ingress.k8s.aws/stack" = "ticketing/ticketing"
  }

  # ALB 대상 그룹. 40-observability 와 같은 태그로 찾는다
  target_groups = {
    backend  = "ticketing/ticketing-backend:8080"
    frontend = "ticketing/ticketing-frontend:80"
  }

  # 대시보드 본문에 채워 넣는 값. 다시 만들면 바뀌는 ID 들이다
  dashboard_vars = {
    account_id  = data.aws_caller_identity.current.account_id
    alb         = data.aws_lb.ingress.arn_suffix
    hc_origin   = data.terraform_remote_state.edge.outputs.health_check["aws-origin"].id
    hc_switch   = data.terraform_remote_state.edge.outputs.dr_health_check.switch
    hc_aws_gate = data.terraform_remote_state.edge.outputs.dr_health_check.aws_gate
    hc_azure    = data.terraform_remote_state.edge.outputs.dr_health_check.azure
    cloudfront  = data.terraform_remote_state.edge.outputs.cloudfront["main"].id
    tg_backend  = data.aws_lb_target_group.app["backend"].arn_suffix
    tg_frontend = data.aws_lb_target_group.app["frontend"].arn_suffix
    vpn_id      = data.terraform_remote_state.vpn.outputs.vpn["azure"].id
    vpn_tunnel1 = data.terraform_remote_state.vpn.outputs.vpn["azure"].tunnel1_address
    vpn_tunnel2 = data.terraform_remote_state.vpn.outputs.vpn["azure"].tunnel2_address
  }

  dashboards = {
    "${local.namespace}-dashboard-dr-monitoring" = "dr-monitoring" # 모니터링 담당의 운영 화면
    "${local.namespace}-dashboard-dr-test"       = "dr-test"       # DR 훈련 화면
  }
}
