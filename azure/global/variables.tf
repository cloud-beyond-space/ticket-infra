# AKS · core Key Vault 관리자로 둘 사람의 Entra ID object ID. 공개 저장소라 값은 terraform.tfvars(git 제외)에만 적는다
#   본인: az ad signed-in-user show --query id -o tsv
# 기본값을 두지 않는다. 비운 채 apply 하면 관리자 권한이 지워진다. kdt-github-action 은 자동으로 들어가므로 적지 않는다
variable "admin_object_ids" {
  type = list(string)
}
