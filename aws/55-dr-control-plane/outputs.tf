output "role_arn" {
  description = "DR 실행 VM 역할 (이름 고정. 워크플로 · dr-cp.env.example 에 같은 값이 적혀 있다)"
  value       = try(aws_iam_role.dr[0].arn, null)
}

output "kubernetes_group" {
  description = "EKS access entry 가 붙이는 쿠버네티스 그룹. dr/control-plane/eks-rbac.yaml 의 subjects 와 같다"
  value       = local.k8s_group
}

output "health_check_ids" {
  description = "Route53 조회를 허용한 헬스 체크 ID"
  value       = local.health_ids
}

output "dr_monitor_role_arn" {
  description = "dr-monitor AKS 판 역할 (이름 고정. dr/monitor/dr-monitor-aks.yaml 에 같은 값이 적혀 있다)"
  value       = try(aws_iam_role.monitor[0].arn, null)
}

