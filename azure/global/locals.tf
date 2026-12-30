locals {
  org       = "OverTheUniverse"
  project   = "TicketService"
  namespace = "${local.org}-${local.project}"

  tags = {
    Organization = local.org
    Project      = local.project
    ManagedBy    = "Terraform"
  }

  github = {
    # GitHub 조직과 그 숫자 ID (gh api orgs/{조직} --jq .id)
    owner    = "cloud-beyond-space"
    owner_id = "369734254"

    # 페더레이션 자격 증명은 subject에 와일드카드(repo:owner/*:*)를 쓸 수 없다
    # 그래서 저장소 × 실행 문맥(subject)마다 자격 증명을 하나씩 만든다 (관리 ID 하나당 최대 20개)
    #   ticket-infra: 인프라 plan · apply, Ticket: 앱 이미지 빌드 · ACR push
    #   저장소 2개 × subject 3개 = 6개
    # 값은 저장소의 숫자 ID (gh api repos/{조직}/{저장소} --jq .id). 불변 형식 subject에 들어간다
    repos = {
      "ticket-infra" = "1497139925"
      "Ticket"       = "1455993479"
    }

    subjects = [
      "ref:refs/heads/main", # main push (apply · 이미지 빌드)
      "pull_request",        # PR (review plan)
      "environment:dev",     # environment: dev 잡 (core deploy)
    ]
  }

  # GitHub Actions가 Azure에 로그인할 때 쓰는 계정과 허용할 실행
  github_actions = {
    issuer   = "https://token.actions.githubusercontent.com"
    audience = "api://AzureADTokenExchange"

    # 두 저장소 모두 불변 형식(조직@ID/저장소@ID)의 subject를 보낸다
    federated_credentials = merge([
      for repo, repo_id in local.github.repos : {
        for s in local.github.subjects :
        "${repo}-${replace(replace(s, ":", "-"), "/", "-")}" => "repo:${local.github.owner}@${local.github.owner_id}/${repo}@${repo_id}:${s}"
      }
    ]...)

    # 이거로 Github actions OIDC 하는 거니까 삭제 금지*************
    # 관리 ID와 그 리소스 그룹을 여기서 만든다
    # 다시 만들면 client_id · object_id가 바뀐다. GitHub Secrets의 client_id를 새 값으로 바꾼다
    identity = {
      name                = "kdt-github-action"
      resource_group_name = "ticket-bootstrap-rg"
      location            = "koreacentral"
    }

    # 구독 범위에 주는 역할
    #   Contributor: 이미지 push와 인프라 배포
    #   역할을 줄 권한은 필요 없다. 앱 · AKS의 역할은 main-app-identity.tf 가 미리 만든다
    role_definition_names = [
      "Contributor"
    ]
  }

  # 워크플로마다 따로 쓰는 관리 ID. 워크플로 하나 = 관리 ID 하나 = GitHub secret 하나
  #   subjects: 로그인을 허용할 ticket-infra의 실행 문맥
  #   roles: 구독 범위 역할, state_role: state 저장소(blob) 역할
  #   cert_vault_role: 인증서 Key Vault(kv-otu-ticket-cert) 역할. 필요한 워크플로만 적는다
  workflow_identities = {
    # azure.shared.plan.yml → secret AZURE_SHARED_PLAN_CLIENT_ID
    "shared-plan" = {
      subjects   = ["pull_request", "ref:refs/heads/main"]
      roles      = ["Reader"]
      state_role = "Storage Blob Data Reader"
    }
    # azure.shared.apply.yml → secret AZURE_SHARED_APPLY_CLIENT_ID
    "shared-apply" = {
      subjects   = ["ref:refs/heads/main"]
      roles      = ["Contributor"]
      state_role = "Storage Blob Data Contributor"
    }
    # azure.cert.renew.yml → secret AZURE_CERT_RENEW_CLIENT_ID
    #   예약 실행 · 수동 실행은 main에서 돈다. 인증서를 올리므로 인증서 볼트에 쓰기 역할을 준다
    "cert-renew" = {
      subjects        = ["ref:refs/heads/main"]
      roles           = ["Reader"]
      state_role      = "Storage Blob Data Contributor"
      cert_vault_role = "Key Vault Certificates Officer"
    }
    # azure.core.plan.yml → secret AZURE_CORE_PLAN_CLIENT_ID
    #   Reader: plan이 리소스를 읽는다. Key Vault 비밀은 관리 API로 쓰기만 해서 plan이 읽지 않는다
    #   Reader에 없는 키 · 접속 정보 조회 권한은 main-app-identity.tf 의 terraform_plan 역할로 준다
    #   apply는 kdt-github-action(Contributor)으로 한다
    "core-plan" = {
      subjects   = ["pull_request", "ref:refs/heads/main"]
      roles      = ["Reader"]
      state_role = "Storage Blob Data Reader"
    }
    # azure.bootstrap-monitor-prometheus.plan.yml → secret AZURE_MONITOR_PLAN_CLIENT_ID
    #   apply는 kdt-github-action(Contributor)으로 한다
    # Template Spec Contributor: plan 이 Jira 알림 배포(ticket-dr-jira-notifier)의 템플릿을 내보내 읽는다
    #   (Microsoft.Resources/deployments/exportTemplate/action). Reader 에는 이 권한이 없다
    "monitor-plan" = {
      subjects   = ["pull_request", "ref:refs/heads/main"]
      roles      = ["Reader", "Template Spec Contributor"]
      state_role = "Storage Blob Data Reader"
    }
    # azure.functions.deploy.yml → secret AZURE_FUNCTIONS_DEPLOY_CLIENT_ID
    #   함수 앱에 zip 을 올린다. terraform 을 돌리지 않아 state 역할이 없다
    "functions-deploy" = {
      subjects = ["ref:refs/heads/main"]
      roles    = ["Contributor"]
    }
  }

  workflow_repo = "ticket-infra"

  # 관리 ID × subject, 관리 ID × 역할로 펼친다
  workflow_federated_credentials = merge([
    for name, w in local.workflow_identities : {
      for s in w.subjects :
      "${name}/${replace(replace(s, ":", "-"), "/", "-")}" => {
        identity = name
        subject  = "repo:${local.github.owner}@${local.github.owner_id}/${local.workflow_repo}@${local.github.repos[local.workflow_repo]}:${s}"
      }
    }
  ]...)

  workflow_roles = merge([
    for name, w in local.workflow_identities : {
      for r in w.roles : "${name}/${r}" => { identity = name, role = r }
    }
  ]...)
}
