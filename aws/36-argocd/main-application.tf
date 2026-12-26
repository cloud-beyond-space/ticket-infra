# EKS의 Argo CD에 앱(Application)을 연결한다. 켜면 앱 저장소 main 의 k8s/overlays/eks-sm 을 따라 자동 배포한다.
# 기본은 꺼져 있다(local.ticket_app.enabled). 켜기 전에 확인할 것:
#   - 앱 저장소 k8s/overlays/eks/kustomization.yaml 의 newTag 가 지금 떠 있는 이미지 태그와 같다
#   - DB 계정이 있다(deploy/aws/init-db-users.sh). 처음 한 번은 손으로 만든다
#   - 켠 뒤에는 deploy/aws/apply.sh 를 쓰지 않는다(둘이 같이 쓰면 서로 덮어쓴다)
#   - apply.sh 로 이미 만든 SecretProviderClass migrate-secrets 가 있으면 Helm 이 "이미 있다"로 멈춘다. 먼저 지운다:
#       kubectl -n ticketing delete secretproviderclass migrate-secrets
# 확인한 것(2026-12-27): 이 Application 의 images · patches 를 로컬에서 렌더링한 결과가 apply.sh 결과와 같다
#   (차이는 Argo CD 동기화 주석과, 이 차트로 옮긴 migrate-secrets 뿐). 실제 클러스터에 켜 보지는 않았다
resource "helm_release" "ticket_app" {
  count = local.ticket_app.enabled ? 1 : 0

  name      = "ticket-app"
  namespace = local.argocd.namespace
  chart     = "${path.module}/charts/ticket-app"

  values = [yamlencode({
    repoURL        = local.ticket_app.repo_url
    targetRevision = local.ticket_app.target_revision
    ecr = {
      backend  = data.terraform_remote_state.compute.outputs.ecr["backend"].repository_url
      frontend = data.terraform_remote_state.compute.outputs.ecr["frontend"].repository_url
    }
    rdsAddress     = data.terraform_remote_state.data.outputs.db["main"].address
    redisAddress   = data.terraform_remote_state.data.outputs.redis["app"].primary_endpoint_address
    certificateArn = data.terraform_remote_state.edge.outputs.acm["origin"].arn
  })]

  depends_on = [helm_release.argocd] # Application CRD 가 먼저 있어야 한다
}
