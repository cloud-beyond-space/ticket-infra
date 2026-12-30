# ECR 저장소는 aws/shared 로 옮겼다. EKS 를 지워도 이미지는 남아야 하기 때문이다
# 이 폴더의 state 에 남아 있던 저장소는 지우지 않고 state 에서만 뺀다
removed {
  from = aws_ecr_repository.backend

  lifecycle {
    destroy = false
  }
}

removed {
  from = aws_ecr_repository.frontend

  lifecycle {
    destroy = false
  }
}
