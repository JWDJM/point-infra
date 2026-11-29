# KEDA
Helm chart `kedacore/keda` 를 ArgoCD Application 으로 설치.
- event-service: Cron + CPU (base/event-service/scaledobject.yaml)
- point-command (보상 Stream consumer, ADR-0024 — 이전엔 core-service): Redis Stream 트리거 (TODO, 지금은 replicas 2 고정) — `redis-streams` scaler 로 consumer group `point-ledger` 의 pending 수 기준. 퀴즈 Stream 이 이벤트별(`event:{id}:rewards`)이라 고정 이름 트리거를 어떻게 걸지는 미정 (ADR-0019)
