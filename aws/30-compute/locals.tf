locals {
  org     = "OverTheUniverse"
  project = "TicketService"
  owner   = "HwangGyeongYoon"
  region  = "ap-northeast-2"

  namespace = lower("${local.org}-${local.project}") # overtheuniverse-ticketservice

  permissions_boundary = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:policy/team-terraform-apply"

  # 노드와 EKS 제어 영역 네트워크 인터페이스가 들어갈 앱 서브넷 (구성도: Zone A·B)
  app_subnet_ids = [
    data.terraform_remote_state.network.outputs.subnet["app-a"].id,
    data.terraform_remote_state.network.outputs.subnet["app-b"].id,
  ]

  eks = {
    name = "main"

    version  = "1.37" # aws eks describe-cluster-versions --default-only 결과의 clusterVersion (예: "1.34")
    role_arn = data.terraform_remote_state.iam.outputs.iamrole["eks-cluster"].arn

    endpoint_private_access = true # 노드는 VPC 안에서 API 서버에 접속
    endpoint_public_access  = true # 내 PC에서 kubectl 접속

    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = false # 만든 주체를 자동으로 등록하지 않는다. 누가 만들어도 같도록 아래 access_roles로 직접 등록한다

    service_ipv4_cidr = "172.20.0.0/16" # VPC 10.0.0.0/16, Azure 172.16.0.0/16 과 겹치지 않게 직접 지정

    # api: 요청 기록, audit: 누가 무엇을 바꿨나, authenticator: IAM 인증. scheduler·controllerManager는 양이 많아 뺀다
    enabled_cluster_log_types = ["api", "audit", "authenticator"]
    log_retention_in_days     = 14
  }

  node_group = {
    name = "main"

    role_arn       = data.terraform_remote_state.iam.outputs.iamrole["eks-node"].arn
    ami_type       = "AL2023_x86_64_STANDARD"
    instance_types = ["c7i.large"] # 부하 테스트(2026-12-18): 크레딧 방식(t3) 대신 고정 성능, 2 vCPU / 4GiB
    capacity_type  = "ON_DEMAND"
    disk_size      = 20

    scaling_config = {
      desired_size = 2 # 구성도: Worker 01(A), Worker 02(B)
      min_size     = 2
      max_size     = 4 # 예매 오픈 때 4대
    }
  }

  # EKS 애드온. 구성도의 aws-node(vpc-cni), kube-proxy, coredns + Pod Identity, Secrets Manager 연동
  addon = {
    vpc_cni            = { name = "vpc-cni" }
    kube_proxy         = { name = "kube-proxy" }
    coredns            = { name = "coredns" }
    pod_identity_agent = { name = "eks-pod-identity-agent" }
    secrets_store_csi = {
      name                 = "aws-secrets-store-csi-driver-provider"
      configuration_values = jsonencode({ "secrets-store-csi-driver" = { syncSecret = { enabled = true } } }) # 앱 infra/eks/secrets-manager.sh 와 같은 설정
    }
  }

  # Container Insights. 노드·파드 지표와 컨테이너 로그를 CloudWatch로 보낸다 (지표 건수만큼 과금된다)
  cloudwatch_observability = {
    name            = "amazon-cloudwatch-observability"
    service_account = "cloudwatch-agent"

    # 기본값은 모든 파드에 추적 에이전트(Application Signals)를 자동으로 끼워 넣는다.
    # 앱 파드의 메모리 한도(512Mi)를 잡아먹고 X-Ray 권한 오류 로그가 쌓이므로 끈다. 노드·파드 지표와 로그 수집은 그대로다
    configuration_values = jsonencode({
      applicationSignals = { enabled = false }
      manager            = { applicationSignals = { autoMonitor = { monitorAllServices = false } } }
    })
    role_arn = data.terraform_remote_state.iam.outputs.iamrole["cloudwatch-agent"].arn
  }

  # 콘솔과 kubectl로 클러스터 안을 조회만 하는 사람 (IAM 사용자 이름). 비밀 값은 볼 수 없다.
  # 만들고 고치는 일은 terraform-apply 역할로 한다
  viewer_users = ["HKY", "LHS", "YYM"]

  # Terraform을 돌리는 IAM 역할의 클러스터 권한
  # plan은 Helm 설치 기록(Kubernetes Secret)을 읽어야 해서 AdminView를 쓴다. ViewPolicy는 Secret을 볼 수 없다
  access_roles = {
    terraform_apply = {
      principal_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/terraform-apply" # 팀원이 PC에서 쓰는 역할
      policy        = "AmazonEKSClusterAdminPolicy"
    }
    github_apply = {
      principal_arn = data.terraform_remote_state.iam.outputs.github_terraform["apply"].arn
      policy        = "AmazonEKSClusterAdminPolicy"
    }
    github_plan = {
      principal_arn = data.terraform_remote_state.iam.outputs.github_terraform["plan"].arn
      policy        = "AmazonEKSAdminViewPolicy"
    }
  }

  # 클러스터 관리자로 추가할 IAM 사용자 이름.
  # kdt13으로 직접 접속해야 하면 아래 주석을 푼다 (IAM 사용자일 때만)
  # JJY, HSM: DR 테스트 기간 동안 파드·노드를 직접 죽이고 되살려야 해서 관리자로 둔다. 테스트가 끝나면 viewer_users로 되돌린다
  admin_users = [
    "JJY",
    "HSM",
    # "kdt13",
  ]

  # 파드 ↔ IAM 역할 연결 (EKS Pod Identity)
  pod_identity = {
    lbc = {
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
      role_arn        = data.terraform_remote_state.iam.outputs.iamrole["lbc"].arn
    }
    backend = {
      namespace       = "ticketing" # 앱 매니페스트의 네임스페이스와 ServiceAccount
      service_account = "backend"
    }
  }

  iamrole = {
    name = "backend-secrets"

    assume_role_policy = data.aws_iam_policy_document.eks_pod_identity_assume_role.json
    policy             = data.aws_iam_policy_document.backend_secret_read.json
  }

  ecr = [
    { name = "backend" },
    { name = "frontend" },
  ]
}
