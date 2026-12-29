# DR-171 · Azure 모니터링 리소스 및 Terraform 인자
TicketService · dev · ticket-infra 4678258 · 인프라팀 전달용

**범위**  DR 감시 화면과 모니터링 경보, 로그 조회 및 알림 경로에 사용되는 Azure 리소스. 원본 코드 기준이며 철거 이후 실환경 인벤토리나 배포 완료 증빙은 아니다. 표현식과 쿼리는 참조용이다. 그대로 tfvars에 넣지 않는다.

## 1. 배포 전 확인
- Azure 지역은 koreacentral, 환경은 dev다. 워크스페이스·리소스 ID, OIDC issuer, 인증 정보는 생성 결과를 사용한다. 구독 ID, 토큰, 이메일 주소, 웹훅 URL은 포함하지 않는다.
- Terraform 표현식은 해당 스택 안에서 평가하고 다른 스택에서는 출력값으로 연결한다.
- MySQL 복제 경보는 mysql_alert.enabled가 true일 때만 생성한다. 지연 기준은 변수 기본 300초, env.dev.tfvars.example 600초다. 배포값을 확인한다. RPO 목표와 별개다.

## 2. 리소스 전체 이름과 참조값

| 범위 | 종류 | 이름 또는 참조 | 인자·용도 |
| --- | --- | --- | --- |
| Azure dev | Microsoft.Resources/resourceGroups | OverTheUniverse-TicketService-dev-rg-core | env=dev |
| Azure dev | Microsoft.ContainerService/managedClusters | OverTheUniverse-TicketService-dev-aks-main | data.azurerm_kubernetes_cluster.this.id |
| Azure dev | Microsoft.DBforMySQL/flexibleServers | otuticket-dev-<random_string.suffix.result>-mysql | azurerm_mysql_flexible_server.this.id · DB=ticketing |
| Azure dev | Microsoft.Monitor/accounts | ticket-dr-azure-monitor | azurerm_monitor_workspace.this.id |
| Azure dev | Microsoft.OperationalInsights/workspaces | OverTheUniverse-TicketService-dev-log-main | PerGB2018 · retention_in_days=var.log_analytics_retention_days |
| Azure dev | Microsoft.Insights/dataCollectionRules | OverTheUniverse-TicketService-dev-dcr-ci | ContainerInsightsExtension · Microsoft-ContainerInsights-Group-Default → ciworkspace · interval=1m · namespaceFilteringMode=Off · enableContainerLogV2=true |
| Azure dev | Microsoft.Insights/dataCollectionEndpoints | MSProm-koreacentral-overtheuniverse-ticketse | AKS 기본 지표 DCE |
| Azure dev | Microsoft.Insights/dataCollectionRules | MSProm-koreacentral-overtheuniverse-ticketservice-dev-aks-main | PrometheusDataSource · Microsoft-PrometheusMetrics → MonitoringAccount1 |
| Azure dev | Microsoft.Insights/dataCollectionRuleAssociations | ContainerInsightsMetricsExtension | AKS 기본 Prometheus 지표 수집 연결 |
| Azure dev | Microsoft.Insights/dataCollectionRules | azurerm_monitor_workspace.this.default_data_collection_rule_id | remote_write 권한 범위 · 작업 영역 기본 DCR |
| Azure dev | Microsoft.ManagedIdentity/userAssignedIdentities | ticket-dr-probe-writer | Monitoring Metrics Publisher · principal_id는 역할 할당, client_id는 인증에 사용 |
| Azure dev | Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials | aks-probes | subject=system:serviceaccount:monitoring:ticket-dr-probe-writer · audience=api://AzureADTokenExchange · issuer=AKS OIDC |
| Azure dev | Microsoft.AlertsManagement/prometheusRuleGroups | ticket-aks-to-eks-probes | interval=PT1M · auto_resolved=true · time_to_resolve=PT5M |
| Azure dev | Microsoft.Insights/actionGroups | ticket-ops-alerts | short_name=ticket-ops · 이메일 / Logic App |
| Azure dev | Microsoft.Insights/actionGroups | OverTheUniverse-TicketService-dev-ag-mysql | short_name=mysql-repl · mysql_alert.enabled 일 때 |
| Azure dev | Microsoft.Logic/workflows | la-ticket-dr-jira-notifier | Jira 알림 · ARM deployment=ticket-dr-jira-notifier |
| Azure dev | Microsoft.Insights/workbooks | d209f3b2-fdc6-41cc-ad6c-a4e704a2b02a | TicketService DR 감시 (AKS) · category=workbook |
| AKS | Deployment | monitoring/ticket-warm-monitor | Prometheus → 127.0.0.1:9115/probe · Alertmanager 127.0.0.1:9093 |
| AKS | ServiceAccount | monitoring/ticket-dr-probe-writer | azure.workload.identity/client-id = remote_write.client_id |

## 3. 플랫폼 경보
AKS는 클러스터 ID, MySQL은 Flexible Server ID를 scopes에 넣는다. MySQL은 별도 작업 그룹을 사용한다.

| name | metric_namespace | metric_name | aggregation | operator | threshold | frequency | window_size | severity |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| ticket-ops-alert-aks-cpu | Microsoft.ContainerService/managedClusters | node_cpu_usage_percentage | Average | GreaterThan | 80 | PT5M | PT5M | 2 |
| OverTheUniverse-TicketService-dev-alert-mysql-repl-lag | Microsoft.DBforMySQL/flexibleServers | replication_lag | Average | GreaterThan | var.mysql_alert.lag_threshold_seconds | PT1M | PT5M | 2 |
| OverTheUniverse-TicketService-dev-alert-mysql-repl-io | Microsoft.DBforMySQL/flexibleServers | Replica_IO_Running | Maximum | LessThan | 1 | PT1M | PT5M | 1 |
| OverTheUniverse-TicketService-dev-alert-mysql-repl-sql | Microsoft.DBforMySQL/flexibleServers | Replica_SQL_Running | Maximum | LessThan | 1 | PT1M | PT5M | 1 |

## 4. Azure Managed Prometheus
AKS 기본 지표는 MSProm DCR로, 자체 Blackbox 지표는 작업 영역 기본 DCR로 보낸다. 아래 3종은 자체 remote_write 허용 목록이다. AKS 기본 지표 전체가 3개라는 의미가 아니다.
- azure/bootstrap-monitor-prometheus 출력 workspace.id, workspace.query_endpoint는 조회용이다. 쓰기에는 remote_write.data_collection_endpoint_id 및 remote_write.data_collection_rule_id로 수집 경로를 확인한다. ID 자체는 쓰기 URL이 아니다.
- remote_write.client_id · remote_write.namespace · remote_write.service_account는 AKS 워크로드 연결에 사용한다. 클러스터 재생성 시 OIDC issuer를 대조한다.
- job=ticket-remote, dr_source=aks-dev, check=healthz 또는 readyz. 30초마다 검사하며 HTTP 200과 본문 status 값 ok 또는 ready가 필요하다. 실제 대상은 상대(EKS) 내부 LB의 8080 포트이며 신규 주소로 확인한다.

| metric_name | check | 의미 | Workbook |
| --- | --- | --- | --- |
| probe_success | healthz | 1 성공, 0 실패 | 01A |
| probe_success | readyz | 1 성공, 0 실패 | 01A |
| probe_http_status_code | healthz | HTTP 코드, 0 미수신 | 01B |
| probe_http_status_code | readyz | HTTP 코드, 0 미수신 | 01B |
| probe_duration_seconds | healthz | 초 | 전송만 |
| probe_duration_seconds | readyz | 초 | 전송만 |

### 경보 그룹 ticket-aks-to-eks-probes · PT1M 평가 · PT5M 자동 해결

| alert | enabled | severity | for | expression |
| --- | --- | --- | --- | --- |
| TicketAksToEksHealthzFailed | True | 2 | PT2M | `min(probe_success{dr_source="aks-dev",job="ticket-remote",check="healthz"}) == 0` |
| TicketAksToEksHealthzMissing | False | 2 | PT1M | `absent_over_time(probe_success{dr_source="aks-dev",job="ticket-remote",check="healthz"}[1m])` |
| TicketAksToEksReadyzFailed | True | 2 | PT2M | `min(probe_success{dr_source="aks-dev",job="ticket-remote",check="readyz"}) == 0` |
| TicketAksToEksReadyzMissing | False | 2 | PT1M | `absent_over_time(probe_success{dr_source="aks-dev",job="ticket-remote",check="readyz"}[1m])` |
| TicketAksToEksMonitoringDataMissing | True | 2 | 추가 대기 없음 | `max(absent_over_time(probe_success{dr_source="aks-dev",job="ticket-remote",check="healthz"}[5m]) or absent_over_time(probe_success{dr_source="aks-dev",job="ticket-remote",check="readyz"}[5m]))` |

## 5. 공유 Workbook 쿼리
01A·01B는 Azure Monitor 작업 영역에서 PromQL로 읽는다. 90초는 표시 구간이다. 02A·02B는 Log Analytics에서 KQL로 읽는다. 02A는 Pod 상태별 개수이며 Ready 판정은 워크로드에서 확인한다.

### 01A

~~~promql
max by (check) (last_over_time(probe_success{job="ticket-remote",dr_source="aks-dev"}[90s]))
~~~

### 01B

~~~promql
max by (check) (last_over_time(probe_http_status_code{job="ticket-remote",dr_source="aks-dev"}[90s]))
~~~

### 02A

~~~kusto
KubePodInventory
| where TimeGenerated > ago(5m)
| where Namespace == "ticketing"
| extend app = tostring(todynamic(PodLabel)[0].app)
| summarize arg_max(TimeGenerated, PodStatus) by Name, app
| summarize pods = count(), lastSeenUtc = max(TimeGenerated) by app, PodStatus
| order by app asc
~~~

### 02B

~~~kusto
ContainerLogV2
| where TimeGenerated > ago(1h)
| where PodNamespace == "ticketing"
| where LogLevel in ("error", "critical", "warning") or tostring(LogMessage) has_any ("ERROR", "Exception")
| project TimeGenerated, PodName, ContainerName, LogLevel, LogMessage = substring(tostring(LogMessage), 0, 400)
| order by TimeGenerated desc
| take 200
~~~

## 6. 대조 경로
azure/bootstrap-monitor-prometheus, azure/core/modules/data, azure/core/modules/platform, modules/monitoring/overlays/aks (프로브 전송 설정. DR-103/azure-probes/prepare.py 는 저장소에 없다)

검증 순서 · 생성 리소스 ID 대조 → Workbook 4개 쿼리 및 경보 대상 확인. 지표 누락을 성공으로 해석하지 않는다.
