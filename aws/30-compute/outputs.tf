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

# 저장소는 aws/shared 가 만든다. 앱 배포 스크립트(deploy/aws/apply.sh)가 이 output 을 읽으므로 이름으로 주소를 조립해 그대로 둔다
output "ecr" {
  value = {
    for repo in local.ecr : repo.name => {
      repository_url = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${local.region}.amazonaws.com/${local.namespace}-ecr-${repo.name}"
    }
  }
}

# kubectl 연결 명령
output "kubeconfig_command" {
  value = "aws eks update-kubeconfig --region ${local.region} --name ${aws_eks_cluster.this.name}"
}
