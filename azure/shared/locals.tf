locals {
  org       = "OverTheUniverse"
  project   = "TicketService"
  namespace = "${local.org}-${local.project}"
  location  = "koreacentral"

  tags = {
    Organization = local.org
    Project      = local.project
    ManagedBy    = "Terraform"
  }

  resource_group = {
    name = "shared"
  }

  # 앱 목록. apps/{앱}(소스) · ACR 저장소 {앱}(이미지) · k8s/apps/{앱}(배포)이 같은 이름으로 대응한다
  # ECR과 달리 ACR은 레지스트리 하나에 저장소가 push할 때 자동으로 생긴다
  apps = ["gallery"]

  # 환경(dev · prod)이 공용으로 사용하는 리소스. 이미지는 한 번 빌드해 모든 환경에 같은 이미지를 배포한다
  acr = {
    # 전역에서 고유해야 하고 영문 · 숫자 5~50자만 허용한다(하이픈 불가)
    # name = "tfcoregalleryaks{UNIQUE-SUFFIX}"
    name = "OverTheUniverseTicketService"

    # Basic · Standard · Premium. 태그 잠금(immutable) · 보존 정책 · Private Link는 Premium 기능이다
    sku = "Standard"

    # 관리자 계정(사용자 이름/암호)을 쓰지 않는다. push는 CI 서비스 주체, pull은 AKS kubelet ID로 한다
    admin_enabled = false

    # ECR lifecycle policy(최근 30개 유지)에 대응한다. ACR Task로 매일 acr purge를 실행한다
    # 무료 크레딧 · Azure for Students 구독은 ACR Task가 막혀 있을 수 있어 기본값은 false다
    purge = {
      enabled          = false
      keep_image_count = 30
      schedule         = "0 18 * * *" # UTC 18:00 = KST 03:00
    }
  }
}
