# Azure 관리형 Prometheus 세팅

2026-12-24 dev에 적용했고 AKS 지표가 들어오는 것을 확인했다.

## 구성

```
AKS 수집 에이전트 → 수집 규칙(MSProm) → 지표 저장소(ticket-dr-azure-monitor) → PromQL 조회
```

수집하려면 두 가지가 모두 필요하다.

- AKS와 수집 규칙의 연결: `azure/bootstrap-monitor-prometheus`가 만든다
- AKS의 수집 스위치: `azure/core`의 `infra_aks_monitor_metrics_enabled`

## 코드

| 위치 | 내용 |
| --- | --- |
| `bootstrap-monitor-prometheus/main-workspace.tf` | 지표 저장소. Terraform으로 지울 수 없게 막아 두었다 |
| `bootstrap-monitor-prometheus/main-managed-prometheus.tf` | 엔드포인트, 수집 규칙, AKS와 규칙의 연결 |
| `bootstrap-monitor-prometheus/main-remote-write.tf` | 클러스터 안의 Prometheus가 지표를 보낼 때 쓰는 관리 ID와 쓰기 권한 |
| `core/modules/platform/main-aks.tf` | 수집 스위치. 기본값은 꺼짐이고 dev는 켜 두었다 |

`bootstrap-monitor-prometheus`는 state가 따로다(`aks/bootstrap-monitor-prometheus/dev/terraform.tfstate`).

## 확인한 것

- 들어오는 지표: node, kubelet, cadvisor, kube-state-metrics, 네트워크(retina)
- 기본 기록 규칙도 새 값을 만든다(`cluster:node_cpu:ratio_rate5m`)
- `bootstrap-monitor-prometheus`와 `core` 모두 적용 뒤 plan에 변경이 없다

## 적용

1. 지표 저장소와 수집 규칙을 적용한다

   ```bash
   cd azure/bootstrap-monitor-prometheus
   terraform init -backend-config=env.dev.backend.hcl
   terraform apply -var-file=env.dev.tfvars
   ```

2. `azure/core/env.dev.tfvars`에서 스위치를 켜고 `core`를 apply한다. 노드 여유를 먼저 확인한다

   ```hcl
   infra_aks_monitor_metrics_enabled = true
   ```

3. 수집 Pod를 확인한다

   ```bash
   kubectl -n kube-system get pods | grep ama-metrics
   kubectl get pods -A | grep Pending
   ```

4. Azure 포털의 지표 저장소에서 PromQL `up`을 조회해 새 값이 들어오는지 본다

5. 교차 감시(AKS → EKS) 결과를 보내려면 감시 Pod를 올린다. `terraform output remote_write`의 `url`, `client_id`, `tenant_id`를 `modules/monitoring/render.cjs aks`에 넘겨 만든 `generated/aks.yaml`을 AKS에 적용한다(순서는 `modules/monitoring/README.md`). 포털에서 PromQL `probe_success{dr_source="aks-dev"}`에 값이 들어오는지 본다. 권한이 퍼지는 데 30분쯤 걸릴 수 있고 그동안은 Prometheus 로그에 403이 찍힌다

AKS를 다시 만들면 연결이 사라진다. `core`, `bootstrap-monitor-prometheus` 순서로 다시 apply한다.

## 노드 메모리

수집을 켠 직후 user 노드가 1대에서 2대(최대치)로 늘었다. 그 사이 frontend 1개와 metrics-server 등이 밀려났다가 다시 떴다.

| 노드 | 남은 메모리(요청량 기준) |
| --- | ---: |
| system | 약 10Mi |
| user 1 | 약 60Mi |
| user 2 | 약 330Mi |

**남은 문제:** backend는 user 노드에만 뜨고 1개에 384Mi가 필요하다. 지금은 들어갈 노드가 없고 user 노드도 더 늘어나지 않아, 장애 전환 때 backend가 뜨지 못한다. user `max_count`를 3으로 올려야 한다.
