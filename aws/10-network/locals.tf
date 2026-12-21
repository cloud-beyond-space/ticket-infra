locals {
  org     = "OverTheUniverse"
  project = "TicketService" # 팀 태그 규칙
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}")

  vpc = {
    name = "main"

    cidr_block           = "10.0.0.0/16"
    enable_dns_support   = true
    enable_dns_hostnames = true
  }

  igw = {
    name = "main"
  }

  # 구성도 Zone A / Zone B → ap-northeast-2a / ap-northeast-2c
  public_subnet = [
    {
      name                    = "public-a"
      cidr_block              = "10.0.0.0/24"
      availability_zone       = "ap-northeast-2a"
      map_public_ip_on_launch = false
      tags                    = { "kubernetes.io/role/elb" = "1" } # LB Controller가 인터넷 ALB 위치를 찾는 태그
    },
    {
      name                    = "public-b"
      cidr_block              = "10.0.1.0/24"
      availability_zone       = "ap-northeast-2c"
      map_public_ip_on_launch = false
      tags                    = { "kubernetes.io/role/elb" = "1" }
    },
  ]

  app_subnet = [
    {
      name              = "app-a"
      cidr_block        = "10.0.10.0/24"
      availability_zone = "ap-northeast-2a"
      tags              = { "kubernetes.io/role/internal-elb" = "1" }
    },
    {
      name              = "app-b"
      cidr_block        = "10.0.11.0/24"
      availability_zone = "ap-northeast-2c"
      tags              = { "kubernetes.io/role/internal-elb" = "1" }
    },
  ]

  db_subnet = [
    {
      name              = "db-a"
      cidr_block        = "10.0.20.0/24"
      availability_zone = "ap-northeast-2a"
    },
    {
      name              = "db-b"
      cidr_block        = "10.0.21.0/24"
      availability_zone = "ap-northeast-2c"
    },
  ]

  cache_subnet = [
    {
      name              = "cache-a"
      cidr_block        = "10.0.30.0/24"
      availability_zone = "ap-northeast-2a"
    },
    {
      name              = "cache-b"
      cidr_block        = "10.0.31.0/24"
      availability_zone = "ap-northeast-2c"
    },
  ]

  natgw = {
    name = "main"

    availability_mode = "regional" # 구성도: Regional NAT Gateway. subnet_id · EIP 지정 없음
  }

  rtb = {
    public = { name = "public" } # 0.0.0.0/0 → IGW
    app    = { name = "app" }    # 0.0.0.0/0 → NAT
    data   = { name = "data" }   # 인터넷 경로 없음 (DB · Redis)
  }

  vpce = {
    s3 = {
      name              = "s3"
      service_name      = "com.amazonaws.ap-northeast-2.s3"
      vpc_endpoint_type = "Gateway" # 무료. ECR 이미지 레이어가 S3를 거치므로 NAT 비용 절감
    }

    secretsmanager = {
      name                = "secretsmanager"
      service_name        = "com.amazonaws.ap-northeast-2.secretsmanager"
      vpc_endpoint_type   = "Interface" # 앱 서브넷(EKS · Lambda)에서 NAT를 거치지 않고 비밀값 조회
      private_dns_enabled = true

      allow_access = {
        port        = 443
        cidr_blocks = ["10.0.10.0/24", "10.0.11.0/24"] # 앱 서브넷만 허용
      }
    }
  }
}
