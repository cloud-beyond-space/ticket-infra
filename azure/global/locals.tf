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
    #   저장소 2개 × subject 4개 = 8개
    # 값은 저장소의 숫자 ID (gh api repos/{조직}/{저장소} --jq .id). 불변 형식 subject에 들어간다
    repos = {
      "ticket-infra" = "1497139925"
      "Ticket"       = "1455993479"
    }

    subjects = [
      "ref:refs/heads/main", # main push (apply · 이미지 빌드)
      "pull_request",        # PR (review plan)
      "environment:dev",     # environment: dev 잡 (core deploy)
      "environment:prod",    # environment: prod 잡 (core deploy)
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

    # 이미 만들어져 있는 관리 ID를 가져다 쓴다. 여기서 만들거나 지우지 않는다
    identity = {
      name                = "kdt-github-action"
      resource_group_name = "ticket-bootstrap-rg"
    }

    # 이미지 push와 인프라 배포를 한다. 역할 할당을 만드는 권한(Role Based Access Control Administrator)은 이 계정에 이미 있다
    role_definition_name = "Contributor"
  }
}
