output "eks" {
  value = {
    (local.eks.name) = {
      name                      = aws_eks_cluster.this.name
      endpoint                  = aws_eks_cluster.this.endpoint
      version                   = aws_eks_cluster.this.version
      cluster_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
    }
  }
}

output "ecr" {
  value = {
    (local.ecr[0].name) = { repository_url = aws_ecr_repository.backend.repository_url }
    (local.ecr[1].name) = { repository_url = aws_ecr_repository.frontend.repository_url }
  }
}

# kubectl 연결 명령
output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${local.region} --name ${aws_eks_cluster.this.name}"
}
