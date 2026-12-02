# ADR-0028: aws-dev 는 상시 운영하고, dev 노드 풀은 system + general 로 줄인다
- 상태: **Accepted** (승인: 2026-12-02 KST, #155 — 팀 합의)
- 날짜: 2026-12-02 KST
- 대체: ADR-0022 의 **dev 적용** (event·monitoring NodePool 을 dev 에서 쓰지 않음 — prod 는 4개 풀 그대로),
  ADR-0023 결과의 "dev 는 작업할 때만 올리는 것을 기본으로 한다" (환경·계층별 state 분리는 그대로)
- 관련: ADR-0002 (EKS + Karpenter), ADR-0022 (노드 풀 분리), ADR-0023 (dev / prod 환경 분리), ADR-0027 (Terraform 이 만드는 Application), #125 (dev 구축), #150 (도메인), #152 (dev 값 축소)
- 논의: #155

## 맥락
- dev 는 **앱 개발자 통합 테스트용**이다. 배포 흐름(CI → ECR → bump PR → ArgoCD)과 실제 연동(RDS 마이그레이션, Valkey Stream,
  Secrets Manager → ESO, Pod Identity, Gateway 라우팅)이 prod 와 같은지 확인한다. 부하·스케일링·운영 기능 PoC 는 prod 에서 한다.
- dev 에 도메인(`dev.<도메인>`, #150)을 붙여 여러 사람이 아무 때나 접속한다.
- ADR-0023 은 "dev 는 작업할 때만 올림" 을 기본으로 했다. 2026-12-02 dev 첫 구축(#125)에서 30-cluster apply 에 약 20분,
  첫 sync 에 수동 조치 2건(ESO webhook 준비 전 sync, ScaledObject 가 Secret 보다 먼저 생성)이 필요했다. 매번 다시 만들면 이 비용이 반복된다.
- 구축 직후 노드 6대(system 2 + general 2 + event 1 + monitoring 1)가 모두 CPU 10% 미만이었다.
  #152 로 레플리카·requests 를 줄인 뒤에도 5대다. 남은 노드 중 event·monitoring 은 노드 풀이 나뉘어 있어서 생긴 노드다.

## 결정
**aws-dev 는 상시 운영한다. dev 의 Karpenter NodePool 은 general 하나만 두고, event·monitoring 워크로드를 general 에 배치한다. prod 는 ADR-0022 그대로다.**

| 항목 | dev | prod |
|---|---|---|
| 운영 | 상시 (30-cluster 를 일상적으로 destroy 하지 않음) | 상시 |
| 노드 풀 | system (MNG) + general (Karpenter) | system + general + event + monitoring (ADR-0022) |
| event-service | general 에 배치 (dev overlay 에서 nodeSelector·toleration 제거) | event 풀 (Spot) |
| 모니터링 스택 | general 에 배치 (values-aws-dev 의 nodeSelector) | monitoring 풀 |
| general 용량 | On-Demand (ADR-0022 그대로) | On-Demand |

- system 풀은 dev 에서도 그대로 둔다. 컨트롤러(Karpenter·ArgoCD·ESO)를 앱과 분리하는 이유(ADR-0022)는 dev 에도 똑같이 적용된다.
- Loki Application 은 Terraform 이 만든다(ADR-0027) → `modules/aws/observability` 에 helm parameter 를 더하는 변수를 두고 dev 만 값을 넣는다.

## 고려한 대안
| 대안 | 장점 | 단점 | 기각 이유 |
|---|---|---|---|
| A. 작업할 때만 올림 (ADR-0023 현행) | 쉬는 시간 비용이 거의 없다 | 상시 접속·도메인이 안 된다. 재구축마다 20분 + 수동 조치 | dev 를 여러 사람이 상시 쓴다 |
| B. 상시 운영 + 노드 풀 4개 유지, 사양만 축소 (#152) | ADR-0022 를 바꾸지 않는다 | 풀마다 노드 1대 → 최소 5대 | 이미 적용했지만 event·monitoring 노드가 남는다 |
| **C. 상시 운영 + dev 노드 풀 system + general** | 노드 3대 안팎. prod 와 같은 매니페스트에 값만 다르다 | dev 에서 노드 격리·Spot 동작을 검증할 수 없다 | **채택** |
| D. C + general 을 Spot | 비용이 더 준다 | 회수 때 dev 접속이 끊긴다. ADR-0022 대안 E 와 같은 문제 | 범위 밖 — 필요하면 따로 결정 |
| E. 야간·주말 워크로드 축소 (스케줄) | 쉬는 시간 노드 비용 절감 | 그 시간에 접속이 안 된다 | 상시 접속 요구와 맞지 않는다 |

## 결과
- 긍정
  - dev 노드가 5대 → 3대 안팎으로 준다 (system 2 + general 1, 파드 requests 에 따라 general 이 1~2대).
  - 재구축 비용이 사라지고, 도메인·외부 연동 주소가 고정된다.
  - 매니페스트는 prod 와 같고 dev overlay·values 의 값만 다르다 (ADR-0023 의 "환경 차이는 값뿐" 유지).
- 부정
  - dev 에서 검증할 수 없는 것: event 풀 Spot 회수·KEDA 사전 확장(#152 로 이미 끔), 노드 풀 격리, monitoring 풀 배치. 이런 변경은 prod 에서 바로 확인한다.
  - 모니터링 스택과 앱이 같은 노드를 쓴다. dev 에서 Prometheus 메모리 사용이 앱에 영향을 줄 수 있다 (#152 로 requests·보존 기간을 줄였다).
  - dev 고정비가 상시 발생한다 (EKS 컨트롤 플레인, system 노드 2, NAT 1, ALB, RDS·Valkey 최소 사양).
- 후속 과제
  - 구현: `k8s/platform/karpenter/overlays/aws-dev`(event·monitoring NodePool 제거), `k8s/overlays/aws-dev`(event-service 배치),
    모니터링 `values-aws-dev.yaml`(kube-prometheus-stack·redis-exporter), `modules/aws/observability` + `envs/aws-dev/30-cluster`(Loki) — 30-cluster 로컬 apply (AGENTS §4.1 ⑤)
  - AGENTS 공통 규칙 Decision Lock "확장" 행의 노드 풀 표기에 dev 예외 반영 (`team/ai/AGENTS.common.md` 버전 올림·동기화)
  - 재구축 대비(재해·업그레이드): 첫 sync 수동 조치 2건을 없애는 개선 (#125 댓글 — ExternalSecret sync-wave 등)
