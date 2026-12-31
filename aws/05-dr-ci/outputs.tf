output "role_arn" {
  description = "dr.control-plane.deploy 워크플로가 맡는 역할 (이름 고정. 워크플로에 같은 값이 적혀 있다)"
  value       = aws_iam_role.ci.arn
}
