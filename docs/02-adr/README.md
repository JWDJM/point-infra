# Architecture Decision Records

기술 선택마다 **맥락 → 결정 → 대안 비교 → 결과(트레이드오프)** 를 남긴다. 면접에서 "왜?"에 답하는 1차 자료.

| # | 제목 | 상태 |
|---|---|---|
| [0001](0001-modular-monolith-with-selective-msa.md) | 모듈러 모놀리스 + 선택적 MSA | Superseded by ADR-0024 |
| [0002](0002-eks-karpenter-over-lambda-asg.md) | 이벤트 확장에 EKS + Karpenter 채택 (Lambda, EC2 ASG 기각) | Accepted |
| [0003](0003-multicloud-pilot-light-dr.md) | 멀티클라우드 Pilot Light DR (GCP) | Accepted |
| [0004](0004-selective-recovery.md) | DR 시 선택적 복구 (모놀리스만) | Accepted |
| [0005](0005-cdc-debezium-replication.md) | Debezium CDC 기반 비동기 복제 | Superseded by ADR-0020 |
| [0006](0006-aurora-postgresql.md) | Aurora PostgreSQL 채택 | Superseded by ADR-0013 |
| [0007](0007-redis-queue-and-dedup.md) | Redis 기반 대기열·중복 방지 | Accepted |
| [0008](0008-kafka-async-ledger-sync.md) | Kafka 비동기 원장 반영 | Superseded by ADR-0019 |
| [0009](0009-terraform-gitops-split.md) | Terraform(인프라) / ArgoCD(워크로드) 역할 분리 | Superseded by ADR-0027 |
| [0010](0010-dr-independence.md) | DR 경로의 AWS 비의존성 (State, 이미지, ArgoCD) | Accepted |
| [0011](0011-manual-failover-approval.md) | 자동 Failover 대신 승인 기반 Failover | Accepted |
| [0012](0012-polyrepo-split.md) | 레포지토리 분리 (infra / backend / frontend) | Accepted |
| [0013](0013-rds-postgresql.md) | Main DB 로 RDS for PostgreSQL 채택 | Accepted |
| [0014](0014-gateway-api.md) | 트래픽 진입에 Gateway API 채택 | Accepted |
| [0015](0015-web-pod-frontend.md) | 프론트엔드를 web 파드로 서빙 | Accepted |
| [0016](0016-dr-dns-failover.md) | DR DNS 전환을 AWS 컨트롤 플레인 없이 수행 | Proposed |
| [0017](0017-quiz-batch-settlement.md) | 퀴즈 이벤트 보상을 이벤트 종료 후 일괄 정산 | Superseded by ADR-0018 |
| [0018](0018-quiz-immediate-reward.md) | 퀴즈 당첨 보상을 다시 즉시 지급 (ADR-0017 철회) | Accepted |
| [0019](0019-redis-stream-ledger-sync.md) | 원장 반영 경로를 Kafka 에서 Redis Stream 으로 변경 (ADR-0008 대체) | Accepted |
| [0020](0020-postgresql-logical-replication.md) | DR 복제를 PostgreSQL 네이티브 논리 복제로 변경 (ADR-0005 대체) | Accepted |
| [0021](0021-spring-boot-4-upgrade.md) | Spring Boot 3.5 → 4.1 업그레이드 | Accepted |
| [0022](0022-eks-node-pool-split.md) | EKS 노드 풀을 system / general / event / monitoring 4개로 분리 | Accepted (dev 적용은 ADR-0028) |
| [0023](0023-terraform-env-split.md) | AWS Terraform 을 dev / prod 환경 × 계층별 state 로 분리, dev VPC `10.11.0.0/16` | Accepted (dev 운영 방식은 ADR-0028) |
| [0024](0024-full-msa-split.md) | core-service 를 user-service · point-command · point-query 로 분리 (ADR-0001 대체) | Accepted |
| [0025](0025-cloudsql-migration-via-vpn.md) | 평시 Cloud SQL 마이그레이션을 EKS db-migration Job 으로 HA VPN 경유 선적용 | Accepted |
| [0026](0026-log-stack-alloy-loki.md) | AWS 로그 수집·저장을 Grafana Alloy + Loki(S3) 로 (observability.md 의 Fluent Bit → CloudWatch Logs 대체) | Accepted |
| [0027](0027-terraform-argocd-app-injection.md) | Terraform 이 만드는 ArgoCD Application 은 클라우드 값(계정·프로젝트 ID) 주입이 필요한 것만 (ADR-0009 대체 — 부트스트랩 범위만 바뀌고 나머지 역할 분리는 그대로) | Accepted |
| [0028](0028-dev-always-on-single-node-pool.md) | aws-dev 상시 운영, dev 노드 풀은 system + general (ADR-0022 의 dev 적용·ADR-0023 의 "작업할 때만 올림" 대체 — prod 는 그대로) | Accepted |
| [0029](0029-dr-promote-least-privilege.md) | DR 승격을 상시 superuser 없이 point_migrator 최소권한으로 수행 | Proposed |
| [0030](0030-maintenance-page-auto-failover.md) | AWS 장애 때 점검 안내 페이지 자동 표시·복구 시 자동 복귀 (Route 53 + GCS 점검 페이지·상시 로드밸런서) | Accepted |
| [0031](0031-failback-workflow-automation.md) | Failback 데이터 단계를 승인 4번 워크플로(SSM → 작업 서버)로 자동화, 보상 consumer 는 DR 깃발로 자동 정지·재개 | Accepted |

## 템플릿
```markdown
# ADR-XXXX: 제목
- 상태: Proposed | Accepted | Superseded by ADR-YYYY
- 날짜: YYYY-MM-DD
## 맥락
## 결정
## 고려한 대안
| 대안 | 장점 | 단점 | 기각 이유 |
## 결과 (긍정 / 부정 / 후속 과제)
```
