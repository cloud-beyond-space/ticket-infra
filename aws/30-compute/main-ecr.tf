#
# backend
#
resource "aws_ecr_repository" "backend" {
  name = "${local.namespace}-ecr-${local.ecr[0].name}"

  image_tag_mutability = "MUTABLE"
  force_delete         = true # 실습 환경: 이미지가 있어도 destroy 가능

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "${local.namespace}-ecr-${local.ecr[0].name}"
  }
}

#
# frontend
#
resource "aws_ecr_repository" "frontend" {
  name = "${local.namespace}-ecr-${local.ecr[1].name}"

  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name = "${local.namespace}-ecr-${local.ecr[1].name}"
  }
}
