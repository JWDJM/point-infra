# 네트워크 설계

## 1. CIDR 계획 (겹침 금지 — VPN 라우팅 전제)

| 환경 | 대역 | 용도 |
|---|---|---|
| AWS Prod VPC (옛 Main) | `10.10.0.0/16` | 운영 (`envs/aws-prod`) |
| AWS Dev VPC | `10.11.0.0/16` | 개발·검증 (`envs/aws-dev`, ADR-0023) |
| GCP DR VPC | `10.20.0.0/16` | DR |
| GKE Pod (secondary) | `10.24.0.0/14` | DR 파드 |
| GKE Service (secondary) | `10.28.0.0/20` | DR 서비스 |
| GCP Private Service Access (Cloud SQL) | `10.30.0.0/20` | Cloud SQL Private IP |
| 로컬 / Docker | `172.16.0.0/12` | 개발 |
| 예약 (향후 리전 확장) | `10.12.0.0/16` ~ `10.19.0.0/16` | - |

> 이 표는 가장 먼저 확정하고 바꾸지 않는다. CIDR 변경은 VPC 재생성 = 사실상 전체 재구축.
> 2026-11-29 KST: AWS Dev VPC `10.11.0.0/16` 추가 (ADR-0023, 예약 대역의 첫 번째). 기본 운영은 prod 만 GCP DR VPN 에 연결한다.

## 2. AWS 서브넷 (3 AZ: 2a / 2b / 2c)

prod 기준. **dev 는 두 번째 자리만 11** (Public `10.11.0~2.0/24`, Private-App `10.11.32/64/96.0/19`, Private-Data `10.11.128~130.0/24`).

| 계층 | AZ-a | AZ-b | AZ-c | 크기 | 배치 리소스 |
|---|---|---|---|---|---|
| Public | 10.10.0.0/24 | 10.10.1.0/24 | 10.10.2.0/24 | 251 IP | ALB, NAT GW |
| Private-App | 10.10.32.0/19 | 10.10.64.0/19 | 10.10.96.0/19 | 8,187 IP | EKS 노드/파드 (VPC CNI) |
| Private-Data | 10.10.128.0/24 | 10.10.129.0/24 | 10.10.130.0/24 | 251 IP | RDS, Redis |
| (예약) | 10.10.160.0/19 ~ | | | | 향후 확장 |

**App 서브넷을 /19로 잡은 이유:** VPC CNI는 파드마다 VPC IP를 소비한다. 이벤트 피크에 Karpenter가 노드를 수십 대 띄우면 /24는 즉시 고갈된다. (대안: Prefix Delegation 활성화)

## 3. 라우팅 및 외부 통신

| 경로 | 구성 | 비고 |
|---|---|---|
| Private → 인터넷 | NAT Gateway | 데모: 1개 (비용), 운영 권장: AZ별 1개 |
| Private → AWS 서비스 | VPC Endpoint — S3 Gateway + Interface(STS, EKS Auth, Secrets Manager, ECR api/dkr). 엔드포인트 정책: Interface 는 우리 계정 principal 만, S3 는 우리 계정 버킷 + AWS 관리 버킷(ECR 레이어·AL2023·SSM) 읽기만. Interface ENI 는 prod 3 AZ · dev 1 AZ. 그 밖의 AWS API 는 NAT 경유 (#256, 나머지 엔드포인트 #300) | 유출 경로 차단(다른 계정 리소스) + 사설 경로 |
| AWS ↔ GCP | AWS Site-to-Site VPN(VGW) ↔ GCP HA VPN (터널 4개, BGP) — root `envs/shared-vpn` (#265) | DR 복제 트래픽 전용 (Cloud SQL → RDS 5432 접속, ADR-0020) |

### HA VPN 구성
```
AWS prod VPC ── VGW (ASN 64512)
   ├─ VPN 연결 1 (CGW 1 = GCP interface 0) ──(Tunnel 1, 2)──┐
   └─ VPN 연결 2 (CGW 2 = GCP interface 1) ──(Tunnel 3, 4)──┴── GCP HA VPN Gateway ── Cloud Router `point-dr-router` (ASN 64514)
```
- TGW 없이 VGW 를 prod VPC 에 직접 붙인다 (연결할 VPC 가 prod 하나뿐, #264). VGW 경로는 App·Data 라우팅 테이블로 전파된다.
- GCP 쪽은 External VPN Gateway `FOUR_IPS_REDUNDANCY` (AWS 터널 외부 IP 4개) — HA VPN 99.99% SLA 구성.
- 터널 inside CIDR: `169.254.10.0/30`·`169.254.10.4/30`·`169.254.11.0/30`·`169.254.11.4/30` (AWS 예약 `169.254.0.0/30`~`169.254.5.0/30`·`169.254.169.252/30` 회피).
- PSK 는 AWS 가 생성한 값을 state 안에서만 GCP 터널로 넘긴다. 레포·tfvars·output 에 두지 않는다.
- GCP는 Cloud SQL Private IP 대역(`10.30.0.0/20`)을 Cloud Router 커스텀 광고로 AWS에 전달해야 한다. (Private Service Access 피어링 대역은 기본 광고되지 않음 → 커스텀 경로 광고 + 피어링 export 설정 필요)
- 반대로 Cloud SQL 이 RDS(Private-Data `10.10.128.0/22` 대역)에 접속하므로, VPN 으로 받은 AWS 경로가 PSA 피어링을 통해 Cloud SQL 쪽에 보여야 한다 (피어링 custom route export). 구독자가 원천에 접속하는 방향이다 (ADR-0020).

## 4. 보안 그룹 (AWS)

| SG | Inbound | From |
|---|---|---|
| sg-alb (`point-<env>-alb`) | 80, 443 | 허용 CIDR (80: `alb_ingress_cidrs`, 443: `alb_https_ingress_cidrs`, 없으면 80 과 같음). `0.0.0.0/0` 은 443 에만, 출시 때 prod (#150). prod 80 은 Route 53 헬스체크 확인 지점 대역(GLOBAL `15.177.0.0/18` + ap-northeast-1·ap-southeast-1·ap-southeast-2, 7개)도 허용 — 관리형 prefix list 는 SG 규칙 한도를 최대 크기만큼 차지해 60 을 넘는다 — ALB 응답 확인 → 실패 시 점검 페이지 (ADR-0030, #508) |
| sg-eks-node | 모든 포트 | sg-alb, 자기 자신 |
| sg-rds | 5432 | sg-eks-node, GCP Cloud SQL 대역 `10.30.0.0/20` (논리 복제 구독, ADR-0020) |
| sg-redis | 6379 | sg-eks-node |

## 5. GCP DR 네트워크

| 리소스 | 값 | 상시 여부 |
|---|---|---|
| VPC `point-dr-vpc` | custom mode | 상시 |
| Subnet `point-dr-subnet` | 10.20.0.0/20 (+ secondary `point-dr-pods`/`point-dr-services`) | 상시 (비용 없음) |
| Private Service Access | 10.30.0.0/20 | 상시 |
| Cloud SQL `point-dr-pg` | PSA 대역 안 사설 IP (공인 IP 없음) | 상시 (논리 복제 구독자, #174) |
| Cloud Router `point-dr-router` | ASN 64514 | 상시 |
| HA VPN 게이트웨이·터널 4개 | `envs/shared-vpn` 에서 생성 (#265) | 상시 (복제 경로) |
| Global Static IP `dr-ingress-ip` | - | 상시 (DNS 사전 등록용) |
| Cloud NAT | - | 장애 시 생성 |
| GKE 컨트롤 플레인 (private, `master_ipv4_cidr`) | 10.20.16.0/28 | 장애 시 생성 (서브넷·보조 대역과 겹치지 않는 곳, #173) |

## 6. DNS

| 레코드 | 유형 | Primary | Secondary |
|---|---|---|---|
| `api.<domain>` | A (Alias) / Failover | AWS Gateway ALB + Health Check | GCP Global Static IP |
| `www.<domain>` | A (Alias) / Failover | AWS Gateway ALB → web 파드 | GCP Gateway(Static IP) → web 파드 |
| TTL | 60s | | |

- Secondary 레코드는 **평시에도 등록**해 둔다 (GCP Static IP를 미리 예약했기 때문에 가능).
- 단, 자동 Failover가 동작하지 않도록 Secondary를 Health Check 없이 두고, 전환 자체는 **Primary Health Check를 강제 실패(Inverted)로 만드는 방식**으로 운영자가 통제한다. (오탐에 의한 Split-brain 방지)
