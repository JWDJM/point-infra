# Runbook: 장애 대응

## 1. 심각도

| 등급 | 정의 | 예시 | 목표 대응 |
|---|---|---|---|
| P1 | 핵심 기능 전체 불가 / 데이터 위험 | 로그인 불가, 리전 장애, CDC 정지 장기화 | 5분 내 인지, 즉시 대응 |
| P2 | 일부 기능 저하 | 이벤트 지연, 원장 반영 지연 | 30분 |
| P3 | 영향 미미 | VPN 터널 1개 Down | 업무 시간 |

## 2. 진단 흐름

```
알람 수신
 ├─ 단일 AZ 문제? → Multi-AZ 자동 복구 대기 + 관찰
 ├─ 특정 서비스 문제? → 최근 배포 확인 → ArgoCD Rollback
 ├─ 데이터 계층 문제? → RDS Failover 상태 / Redis(보상 Stream 포함) 확인
 └─ 리전/사업자 수준 문제?
      ├─ AWS Health Dashboard 확인
      ├─ 15분 이상 지속 예상 또는 복구 시점 불명
      └─ → 장애 선언 → [DR Runbook](../../06-disaster-recovery/dr-runbook.md)
```

## 3. 공통 조치
| 상황 | 조치 |
|---|---|
| 잘못된 배포 | Git revert → ArgoCD 자동 동기화 (또는 ArgoCD UI Rollback) |
| 노드 부족 | Karpenter 로그, Spot 용량 오류 시 NodePool에 On-Demand 허용 |
| DB 커넥션 고갈 | HikariCP 설정, RDS Proxy 도입 검토 |
| 보상 Stream pending 폭증 | point consumer 레플리카 확장 (consumer group 이라 파티션 상한 없음 — DB 커넥션 수가 상한) |

## 4. 사후 (Postmortem)
- 템플릿: 타임라인 / 영향 / 근본 원인 / 잘된 점 / 개선 과제 (Blameless)

## RDS 백업에서 복구 (prod)

| 백업 | 보관 | 쓰임 |
|---|---|---|
| RDS 자동 백업 (PITR) | 7일 | 최근 7일 안의 **특정 시각**으로 되돌릴 때 (실수로 지운 데이터 등) |
| AWS Backup `point-prod-backup-vault` | 일간: 매일 02:00 KST·35일 / 월간: 매월 1일 02:00 KST·1년 | 7일보다 오래된 시점(일 단위), 월초 시점 재현(감사) (#236) |
| 최종 스냅샷 `point-prod-pg-final` | 인스턴스 삭제 시 1개 | 실수로 인스턴스를 지웠을 때 |

```bash
# 복구 지점 확인 (읽기)
aws backup list-recovery-points-by-backup-vault --backup-vault-name point-prod-backup-vault \
  --query 'RecoveryPoints[].[CreationDate,Status,RecoveryPointArn]' --output table
```

- 복원은 **항상 새 인스턴스**로 만든다 (기존 인스턴스를 덮어쓰지 않는다). 새 인스턴스는 Terraform 밖 리소스라 AGENTS §4.1 표에 없는 작업(④)이다 — 장애 대응으로 복원할 때는 incident 이슈에 사전 기록 후 진행하고, 정기 복원 테스트 절차는 별도로 정한다 (#236)
- 포인트 원장은 append-only 다 — 복원 인스턴스에서 필요한 행만 확인·비교하고, 운영 DB 에 직접 덮어쓰지 않는다 (AGENTS §4)


## 네트워크 흐름 조회 — VPC Flow Logs (#252)

| 환경 | 로그 그룹 | 보존 |
|---|---|---|
| dev | `/aws/vpc/point-dev/flow-logs` | 14일 |
| prod | `/aws/vpc/point-prod/flow-logs` | 30일 |

ACCEPT·REJECT 모두 기록한다. 필드는 기본 + `pkt-srcaddr`·`pkt-dstaddr`(NAT 뒤 실제 파드 IP) + `flow-direction`. 집계 간격 10분이라 시각은 ±10분 오차가 있다.

CloudWatch Logs Insights 에서 위 로그 그룹을 선택하고 실행한다 (읽기).

```
# 외부로 나간 상위 목적지 (파드 IP 기준, 최근 1시간 범위로 조회)
fields @message
| parse @message "* * * * * * * * * * * * * * * * *" as version, account, eni, srcaddr, dstaddr, srcport, dstport, protocol, packets, bytes, start, end, action, status, pkt_src, pkt_dst, direction
| filter action = "ACCEPT" and direction = "egress" and not isIpv4InSubnet(pkt_dst, "10.0.0.0/8")
| stats sum(bytes) as total_bytes by pkt_src, pkt_dst
| sort total_bytes desc
| limit 20
```

```
# 거부된 연결 — 보안그룹·NACL 이 막은 것만 (NetworkPolicy 가 막은 연결은 여기 안 나온다)
... (parse 동일)
| filter action = "REJECT"
| stats count(*) as n by pkt_src, pkt_dst, dstport
| sort n desc
| limit 20
```

- 위 쿼리는 처음 쓸 때 실제 로그로 한 번 확인한다 (필드 순서는 `log_format` 과 같아야 한다 — `modules/aws/vpc/flow_logs.tf`)
- NetworkPolicy(#254)가 막은 연결은 파드 쪽에서 막혀 Flow Logs 에 보이지 않는다 — 노드 에이전트 로그로 본다 (terraform-guide "VPC CNI NetworkPolicy")
- NAT Gateway 를 지난 트래픽은 NAT ENI 의 `srcaddr` 가 NAT IP 로 보인다. 어느 파드가 보냈는지는 `pkt-srcaddr` 로 본다
