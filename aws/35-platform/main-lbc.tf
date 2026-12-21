resource "helm_release" "lbc" {
  name       = local.lbc.name
  repository = local.lbc.repository
  chart      = local.lbc.chart
  version    = local.lbc.version
  namespace  = local.lbc.namespace

  # 컨트롤러 파드가 뜰 때까지 기다린다. 안 뜨면 apply가 실패로 끝난다
  wait    = true
  timeout = 600

  set = [
    { name = "clusterName", value = local.cluster_name },
    { name = "region", value = local.region },
    { name = "vpcId", value = local.vpc_id }, # 노드 메타데이터를 읽지 않게 직접 넘긴다
    { name = "serviceAccount.create", value = "true" },
    { name = "serviceAccount.name", value = local.lbc.service_account },
  ]
}
