# 콘솔 · CLI로 이미 만든 dev 리소스를 새로 만들지 않고 state로 가져온다. 첫 apply가 끝나면 이 파일은 지워도 된다
locals {
  import_rg = "/subscriptions/253d5695-ca9f-4fd2-9605-e6a4f2330993/resourceGroups/OverTheUniverse-TicketService-dev-rg-core/providers"
}

import {
  to = azurerm_monitor_workspace.this
  id = "${local.import_rg}/Microsoft.Monitor/accounts/ticket-dr-azure-monitor"
}

import {
  to = azurerm_monitor_data_collection_endpoint.prometheus
  id = "${local.import_rg}/Microsoft.Insights/dataCollectionEndpoints/MSProm-koreacentral-overtheuniverse-ticketse"
}

import {
  to = azurerm_monitor_data_collection_rule.prometheus
  id = "${local.import_rg}/Microsoft.Insights/dataCollectionRules/MSProm-koreacentral-overtheuniverse-ticketservice-dev-aks-main"
}

import {
  to = azurerm_user_assigned_identity.remote_write
  id = "${local.import_rg}/Microsoft.ManagedIdentity/userAssignedIdentities/ticket-dr-probe-writer"
}

import {
  to = azurerm_federated_identity_credential.remote_write
  id = "${local.import_rg}/Microsoft.ManagedIdentity/userAssignedIdentities/ticket-dr-probe-writer/federatedIdentityCredentials/aks-probes"
}

import {
  to = azurerm_role_assignment.remote_write
  id = "/subscriptions/253d5695-ca9f-4fd2-9605-e6a4f2330993/resourceGroups/MA_ticket-dr-azure-monitor_koreacentral_managed/providers/Microsoft.Insights/dataCollectionRules/ticket-dr-azure-monitor/providers/Microsoft.Authorization/roleAssignments/907df471-c192-4672-bbe1-d9811c649631"
}
