# FinOps — 비용 모델과 절감 전략

> 금액은 설계 단계 추정치이며, 구축 후 Cost Explorer 실측값으로 갱신한다. 리전·시점별 단가는 AWS/GCP 가격 계산기로 재확인할 것.

## 1. 비용 구조 원칙

| 구분 | 평시 | 이벤트 시 | DR 시 |
|---|---|---|---|
| user-service·point-command·point-query 컴퓨팅 | On-Demand (서비스당 2파드, point-query 는 KEDA) | 동일 | GKE 소형 노드풀 |
| event 컴퓨팅 | 0~1 노드 | Karpenter Spot 확장 | **0 (배포 안 함)** |
| DB | RDS PostgreSQL | 동일 | Cloud SQL (이미 존재) |
| DR 상시 비용 | Cloud SQL + VPN (양측 터널) + Static IP | 동일 | + GKE |

## 2. DR 전략별 비용 비교 (산정 틀)

| 항목 | Active-Active | Warm Standby | **Pilot Light (채택)** |
|---|---|---|---|
| DR 컴퓨팅 | Main과 동일 | 축소 클러스터 상시 | **0** |
| DR DB | 동일 사양 | 축소 사양 | 축소 사양 |
| DR 캐시 (Redis) | 필요 | 필요 | **불필요** (선택적 복구) |
| 데이터 동기화 | 양방향 (충돌 해결) | 단방향 | 단방향 |
| 월 DR 비용 (상대) | ~100% | ~30~50% | **~10~20%** |
| RTO | ~0 | 수 분 | ≤ 30분 |

→ 실측 후 `월 $` 값으로 표를 채워 포트폴리오에 첨부.

### Pilot Light 상시 고정비 (트래픽과 무관하게 24시간 과금)
| 항목 | 과금 단위 | 비고 |
|---|---|---|
| Cloud SQL (DR 구독자) | 인스턴스 vCPU·메모리 시간 + 스토리지 | 축소 사양, `prevent_destroy` 로 상시 유지 |
| AWS Site-to-Site VPN | **VPN 연결 시간당** (터널 2개 포함) + 전송량 | HA 구성 시 연결 수만큼 증가 |
| GCP HA VPN | **터널 시간당** (HA = 터널 2개 이상) + 이그레스 | AWS 쪽과 별도로 양측 모두 과금 |
| 클라우드 간 데이터 전송 | AWS 아웃바운드 GB 당 | 복제 변경량에 비례 (평시 작음) |
| GCP Static IP | 예약 IP 시간당 | 미사용 상태 예약도 과금 |

> **트레이드오프:** 위 항목은 관리형 서비스의 고정비라 트래픽이 작을수록 Main 대비 DR 비용 비중이 커진다. 소규모(학습·초기) 환경에서는 "~10~20%" 보다 높게 나올 수 있으며, 트래픽·데이터가 커질수록 비중이 내려간다. 실측 시 고정비(VPN·Cloud SQL)와 변동비(전송량)를 분리해 손익분기점을 기록한다.

## 3. 절감 레버

| 레버 | 적용 | 기대 효과 |
|---|---|---|
| Karpenter Spot + 다양한 인스턴스 패밀리 | event NodePool | On-Demand 대비 큰 폭 절감, 회수 시 재배치 |
| Consolidation | Karpenter `consolidationPolicy: WhenEmptyOrUnderutilized` | 이벤트 후 노드 자동 회수 |
| KEDA Cron 사전 확장 | 이벤트 시간에만 확장 | 상시 대기 레플리카 제거 |
| VPC Endpoint | ECR/S3 트래픽 | NAT 처리 비용 절감 |
| NAT Gateway 1개 (학습 환경) | Public subnet 1곳 | NAT 고정비 절감 (가용성 트레이드오프 문서화) |
| Graviton (ARM) | user·point 서비스 노드 | 동일 성능 대비 비용 절감 (멀티아키 이미지 필요) |
| dev 최소 사양 (ADR-0028) | aws-dev 상시 운영: 노드 풀 system + general, 레플리카 1, Alertmanager 없음 (#152) | dev 노드 6 → 3대 안팎 |
| Kafka(MSK) 제거 | 원장 반영 → Redis Stream (ADR-0019), DR 복제 → PostgreSQL 논리 복제 (ADR-0020) | MSK 브로커·MSK Connect 고정비 제거 |

## 4. 태깅 정책 (비용 배분)

| 태그 | 예시 |
|---|---|
| `project` | point-platform |
| `env` | main / dr-standby / dr-compute |
| `component` | user-service / point-command / point-query / event / data / network |
| `cost-center` | portfolio |

## 5. 측정 계획
- [ ] 평시 1주 비용 (이벤트 없음)
- [ ] 이벤트 1회(부하 테스트) 추가 비용
- [ ] DR 훈련 1회(GKE 1시간) 추가 비용
- [ ] "1:1 Active-Active였다면" 시뮬레이션 비용 → 절감률 계산
