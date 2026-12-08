# KEDA
Helm chart `kedacore/keda` 를 ArgoCD Application 으로 설치.
- event-service: Cron + CPU (base/event-service/scaledobject.yaml)
- point-command (보상 Stream consumer, ADR-0024): Cron + CPU (base/point-command/scaledobject.yaml, #270). `redis-streams` scaler 는 쓰지 않는다 — 보상 Stream 이름이 이벤트·날짜마다 바뀌어(`event:{id}:rewards`, `attendance:{yyyyMMdd}:rewards`) 고정 이름 1개만 보는 트리거로는 적체를 셀 수 없다. 적체 기준 확장(앱 지표 + Prometheus 트리거)은 부하 테스트(#17) 결과를 보고 정한다
- user-service (로그인, ADR-0024): Cron + CPU (base/user-service/scaledobject.yaml, #314). 이벤트 전 로그인 집중 — 수요일 09:45 부터 사전 확장, bcrypt 가 CPU 를 많이 써서 CPU 60% 기준
