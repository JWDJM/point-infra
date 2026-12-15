# 아키텍처 개요

## 1. 설계 원칙

1. **필요한 곳만 쪼갠다** — 트래픽 패턴이 다른 도메인만 MSA로 분리한다.
2. **평시 비용 ≒ 최소, 피크 성능 = 최대** — 확장은 초 단위, 축소는 0에 가깝게.
3. **DR은 "전부 복구"가 아니라 "비즈니스 생존"** — 돈(포인트)과 로그인부터 살린다.
4. **모든 것은 코드로** — 인프라는 Terraform, 워크로드는 Git(ArgoCD)이 진실의 원천.
5. **벤더 종속 최소화** — 컴퓨팅은 Kubernetes 표준, 데이터는 PostgreSQL 표준.

## 2. 전체 구성

```
[사용자]
   │
   ▼
Route 53 ── Failover Record (Primary: AWS ALB / Secondary: GCP Static IP)
   │
   ├────────────────────────── AWS ap-northeast-2 (Main) ─────────────────────────────┐
   │  Internet Gateway                                                                │
   │      ▼                                                                           │
   │  AWS WAF (리전 Web ACL: 관리형 규칙 + IP Rate Limit, #209) ← 통과한 요청만       │
   │      ▼                                                                           │
   │  ALB  ← Gateway API (AWS Load Balancer Controller)                               │
   │      ├─ /api/events/**  → event-service  (Karpenter NodePool event: spot)        │
   │      ├─ /api/points/use → point-command  ┐                                       │
   │      ├─ /api/points/**  → point-query    ├ (NodePool general: On-Demand)         │
   │      ├─ /api/**         → user-service   ┘  /api/auth·/api/users                 │
   │      └─ /**             → web (SPA 정적, nginx)                                   │
   │                                                                                  │
   │  event-service ──Lua──▶ ElastiCache Valkey (대기열, 중복방지, 재고 카운터)           │
   │                           └─ 당첨 시 같은 Lua 에서 XADD → Redis Stream (*:rewards)  │
   │                            └──▶ point-command consumer group ──▶ RDS             │
   │                                                                                  │
   │  RDS PostgreSQL (PUBLICATION dr_publication) ── 논리 복제 ─────────┐             │
   └──────────────────────────────────────────────────────────────────┼─────────────┘
                                                        HA VPN (IPsec, BGP)
   ┌──────────────────────── GCP asia-northeast3 (DR) ─────────────────┼─────────────┐
   │ [상시 - gcp-dr-standby]                                            ▼             │
   │   VPC, Cloud SQL for PostgreSQL (Private IP, SUBSCRIPTION — RDS 에 접속해 수신), │
   │   Global Static IP,                                                              │
   │   Artifact Registry (이미지 이중 푸시), Secret Manager, GCS(Terraform State)       │
   │ [장애 시 - gcp-dr-compute]                                                        │
   │   GKE (Standard, Spot 미사용) → Terraform 이 ArgoCD 설치(helm_release)             │
   │     + Application root-gcp-dr·apps-gcp-dr 생성 (ADR-0027)                          │
   │   → user·point-command·point-query 배포, /api/events/** 는 maintenance 응답      │
   └──────────────────────────────────────────────────────────────────────────────────┘
```

## 3. 컴포넌트 책임

| 컴포넌트 | 책임 | 비고 |
|---|---|---|
| WAF (리전, ALB 연결) | 매크로/봇 차단, IP Rate Limit | 이벤트 1차 방어선. `global/aws/waf` 가 환경별 Web ACL 을 만들어 Gateway ALB 에 연결 (#209). 그림은 트래픽이 검사받는 순서(IGW → WAF → ALB)로 그린다 — WAF 는 VPC 안 장비가 아니라 ALB 에 연결되는 리전 리소스 |
| ALB | 경로 기반 라우팅, TLS 종료(도메인·ACM 후) | Gateway API(Gateway, HTTPRoute)로 관리 |
| web | 프론트엔드 SPA 정적 서빙 (nginx, non-root) | DR 시 같은 이미지를 GKE 에 배포 |
| user-service | 회원·인증, JWT 발급·JWKS | 나머지 서비스는 공개키로 자체 검증 (ADR-0024) |
| point-command | 포인트 사용 + 보상 Stream 적립 (원장 쓰기 전담) | 원장은 DB 권한상 INSERT 만 |
| point-query | 잔액·내역·원장 집계, `/api/health` | 읽기 전용 계정 + read-only 커넥션, KEDA(CPU, 이벤트 때 임시 Cron)로 따로 확장 (DR 은 HPA) |
| event-service | 이벤트 참여, 대기열, 선착순 판정 | Stateless, Redis에 상태 위임 |
| Redis | 대기열, 중복 참여 방지, 선착순 카운터, 당첨 결과 Stream (원장 반영 버퍼) | 판정과 `XADD` 를 Lua 한 번에 원자 처리. Multi-AZ 필수 (ADR-0019) |
| RDS PostgreSQL | 원장(Source of Truth) | Multi-AZ, 논리 복제 활성화 |
| PostgreSQL 논리 복제 | AWS → GCP 실시간 복제 (RDS PUBLICATION → Cloud SQL SUBSCRIPTION) | 복제 Lag = RPO (ADR-0020) |
| Cloud SQL | DR 시 Primary DB로 승격 | 평시 쓰기 금지 (구독 apply 만, 앱 계정 NOLOGIN) |
| 노드 풀 (ADR-0022) | system(관리형 노드그룹, 컨트롤러 전용) + Karpenter NodePool general(앱, On-Demand) / event(event-service, Spot 우선) / monitoring(On-Demand) | 컨트롤러·앱·폭주·관측을 서로 격리 |
| Karpenter | 앱·이벤트·모니터링 노드 프로비저닝 | Pending 파드에 맞춰 EC2 직접 생성, event 는 Spot 우선 |
| KEDA | Cron 기반 사전 스케일 + Redis Stream pending 기반 consumer 확장 | HPA 보완 |
| ArgoCD | 클러스터 상태를 Git과 동기화 | AWS/GCP 각 클러스터에 독립 설치 |

## 4. 요청 흐름

### 4.1 평시 — 포인트 잔액 조회
`Client → (WAF) ALB → point-query → RDS → 응답` (화면은 `Client → ALB → web`)

### 4.2 이벤트 — 퀴즈 정답 포인트 지급
1. `POST /api/events/{id}/answers` → event-service
2. Redis `SADD event:{id}:participants` (Set) 로 중복 참여 차단 — 2~4단계는 Lua 한 번으로 원자 처리 (ADR-0007, 0019)
3. 제출한 답을 `event:{id}:answer` 와 비교 (대소문자·공백 무시) — 오답이면 422, 참여 기회는 소모. 정답이면 Redis `DECR event:{id}:stock` ≥ 0 이면 당첨 (Lua로 원자 처리)
4. 당첨 시 같은 스크립트에서 `XADD event:{id}:rewards` (idempotencyKey=eventId:userId)
5. 클라이언트에는 즉시 "지급 예정" 응답 (202 Accepted)
6. point-command 가 consumer group `point-ledger` 로 Stream 을 읽어 멱등키 유니크 제약으로 원장에 반영 → `XACK` → 잔액 갱신 (퀴즈·출석 모두 즉시, ADR-0018)

### 4.3 DR — AWS 리전 장애
1. Route 53 Health Check 실패 감지 + 운영자 장애 선언
2. GitHub Actions `dr-failover` 워크플로 수동 승인 → `gcp-dr-compute` Terraform apply
3. GKE 생성 → 같은 apply 에서 Terraform(`modules/gcp/argocd-bootstrap`)이 ArgoCD 를 설치하고 Application `root-gcp-dr`(플랫폼)·`apps-gcp-dr`(앱, Artifact Registry 주소 주입)을 만든다 (ADR-0027) → ArgoCD 가 `overlays/gcp-dr` 동기화 → db-migration Job + user-service·point-command·point-query 배포
4. Cloud SQL 구독 해제(slot 연결 끊고 DROP), 시퀀스 보정, 앱 계정 쓰기 허용
5. Route 53 Secondary 레코드(GCP Static IP)로 트래픽 전환
   → 상세: [dr-runbook](../06-disaster-recovery/dr-runbook.md)

## 5. 관련 문서
- [hybrid-msa.md](hybrid-msa.md) · [network-design.md](network-design.md) · [data-architecture.md](data-architecture.md)
- [ADR 목록](../02-adr/README.md)
