locals {
  org      = "OverTheUniverse"
  project  = "TicketService"
  location = "koreacentral"

  namespace = "${local.org}-${local.project}-${var.env}"

  tags = {
    Organization = local.org
    Project      = local.project
    Environment  = var.env
    ManagedBy    = "Terraform"
    Purpose      = "dr-switch"
  }

  switch = {
    blob_name = "aws-allowed.txt"
  }
}
