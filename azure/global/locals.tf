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

    # Entra ID 페더레이션 자격 증명은 subject에 와일드카드(repo:owner/*:*)를 쓸 수 없다
    # 그래서 저장소 × 실행 문맥(subject)마다 자격 증명을 하나씩 만든다 (앱 하나당 최대 20개)
    #   ticket-infra: 인프라 plan · apply, Ticket: 앱 이미지 빌드 · ACR push
    #   저장소 2개 × subject 4개 × 형식 2개 = 16개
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

  # AWS IAM OIDC provider + 역할 대신 Entra ID 앱 등록 + 서비스 주체 + 페더레이션 자격 증명을 사용한다
  # Entra ID는 GitHub OIDC 발급자를 기본으로 신뢰하므로 OIDC provider 리소스를 따로 만들지 않는다
  github_actions = {
    name = "github-actions"

    issuer   = "https://token.actions.githubusercontent.com"
    audience = "api://AzureADTokenExchange"

    # 이름 형식(2026-07-15 이전 저장소)과 불변 형식(이후 저장소)의 subject를 모두 등록한다
    federated_credentials = merge([
      for repo, repo_id in local.github.repos : merge(
        {
          for s in local.github.subjects :
          "${repo}-${replace(replace(s, ":", "-"), "/", "-")}" => "repo:${local.github.owner}/${repo}:${s}"
        },
        {
          for s in local.github.subjects :
          "${repo}-id-${replace(replace(s, ":", "-"), "/", "-")}" => "repo:${local.github.owner}@${local.github.owner_id}/${repo}@${repo_id}:${s}"
        }
      )
    ]...)

    # AdministratorAccess에 대응한다. core가 역할 할당(Role Assignment)을 만들어야 하므로 Contributor로는 부족하다
    role_definition_name = "Owner"
  }
}
