#
# DR 실행 VM(dr-control-plane, Azure) 이 AWS 를 부를 권한 (DR 팀 추가)
#   VM 관리 ID 토큰(Entra ID) → 이 IAM 역할(AssumeRoleWithWebIdentity). 장기 액세스 키가 없다
#   VM 안에서는 /opt/dr-cp/aws-web-identity.sh 가 credential_process 로 이 역할을 맡는다(STS 는 us-east-1)
#   enabled = false 가 기본이다. AWS 담당이 검토하고 값을 채운 뒤 true 로 apply 한다
#
# 공유 스택(00-iam, 30-compute)은 고치지 않는다. EKS access entry 도 여기서 만든다
# EKS 안 권한(쿠버네티스 Role)도 이 스택이 dr/control-plane/eks-rbac.yaml 을 읽어 넣는다(그룹 dr-control-plane)

# Entra ID 발급자 신뢰 등록. 계정에 URL 당 하나만 만들 수 있다(이미 있으면 import)
resource "aws_iam_openid_connect_provider" "entra" {
  count = var.enabled ? 1 : 0

  url            = "https://${local.entra_issuer}"
  client_id_list = local.audiences

  tags = {
    Name = "${local.namespace}-oidc-entra"
  }

  lifecycle {
    precondition {
      condition     = alltrue([for id in [var.azure_tenant_id, var.identity_principal_id, var.identity_client_id] : can(regex("^[0-9a-f-]{36}$", id))])
      error_message = "azure_tenant_id, identity_principal_id, identity_client_id 를 azure/dr-control-plane output identity 값으로 채운다"
    }
  }
}

resource "aws_iam_policy" "dr" {
  count = var.enabled ? 1 : 0

  name        = "${local.namespace}-iampolicy-dr-control-plane"
  description = "DR 실행 VM: 판단 · 전환 · 복귀 스크립트(dr/)가 부르는 AWS API"
  policy      = data.aws_iam_policy_document.dr.json

  tags = {
    Name = "${local.namespace}-iampolicy-dr-control-plane"
  }
}

resource "aws_iam_role" "dr" {
  count = var.enabled ? 1 : 0

  name                 = local.role_name
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = local.permissions_boundary # 팀 규칙
  max_session_duration = 3600

  tags = {
    Name = local.role_name
  }

  depends_on = [aws_iam_openid_connect_provider.entra]
}

resource "aws_iam_role_policy_attachment" "dr" {
  count = var.enabled ? 1 : 0

  role       = aws_iam_role.dr[0].name
  policy_arn = aws_iam_policy.dr[0].arn
}

# EKS 접근: 역할 → 쿠버네티스 그룹 dr-control-plane. 정책 연결(cluster-admin 등)은 하지 않고 RBAC 매니페스트로 좁게 준다
resource "aws_eks_access_entry" "dr" {
  count = var.enabled ? 1 : 0

  cluster_name      = local.eks_name
  principal_arn     = aws_iam_role.dr[0].arn
  kubernetes_groups = [local.k8s_group]
  type              = "STANDARD"
}

# EKS 안 Role · Binding. 파일 하나를 문서 단위로 나눠 그대로 넣는다(파일이 원본, 여기서 다시 적지 않는다)
locals {
  eks_rbac_docs = [
    for d in split("\n---\n", file("${path.module}/../../dr/control-plane/eks-rbac.yaml")) :
    yamldecode(d) if try(yamldecode(d), null) != null
  ]
}

resource "kubernetes_manifest" "rbac" {
  # 조건을 for 안에 둔다(문서마다 모양이 달라 "? {...} : {}" 는 타입이 안 맞는다)
  for_each = {
    for d in local.eks_rbac_docs : "${d.kind}/${try(d.metadata.namespace, "-")}/${d.metadata.name}" => d if var.enabled
  }

  manifest = each.value

  depends_on = [aws_eks_access_entry.dr]
}
