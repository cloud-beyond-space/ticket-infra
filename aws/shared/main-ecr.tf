# 앱 이미지 저장소. EKS 와 수명이 다르다: 다른 폴더를 전부 지웠다 다시 올려도 이미지는 남아야 한다
# 그래서 GitHub Actions 목록(aws.terraform.yml)에 넣지 않고 bootstrap, 00-iam 처럼 한 번만 직접 적용한다
import {
  for_each = var.import_existing ? local.ecr : toset([])

  to = aws_ecr_repository.this[each.key]
  id = "${local.namespace}-ecr-${each.key}"
}

resource "aws_ecr_repository" "this" {
  for_each = local.ecr

  name = "${local.namespace}-ecr-${each.key}"

  image_tag_mutability = "MUTABLE"
  force_delete         = false # 이미지가 있으면 지워지지 않는다

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "${local.namespace}-ecr-${each.key}"
  }

  # 이미지가 없으면 EKS 가 앱을 받지 못하고, 앱 저장소의 빌드(ECR · ACR 동시 push)도 실패한다
  lifecycle {
    prevent_destroy = true
  }
}
