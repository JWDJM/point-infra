# KEDA
Helm chart `kedacore/keda` 를 ArgoCD Application 으로 설치.
- event-service: CPU (base/event-service/scaledobject.yaml)
- point-command (보상 Stream consumer, ADR-0024): CPU (base/point-command/scaledobject.yaml, #270). `redis-streams` scaler 는 쓰지 않는다 — 보상 Stream 이름이 이벤트·날짜마다 바뀌어(`event:{id}:rewards`, `attendance:{yyyyMMdd}:rewards`) 고정 이름 1개만 보는 트리거로는 적체를 셀 수 없다. 적체 기준 확장(앱 지표 + Prometheus 트리거)은 부하 테스트(#17) 결과를 보고 정한다
- user-service (로그인, ADR-0024): CPU (base/user-service/scaledobject.yaml, #314). bcrypt 가 CPU 를 많이 써서 CPU 60% 기준
- point-query (조회, ADR-0024): CPU (base/point-query/scaledobject.yaml, #372). HPA 이름은 `point-query` (예전 HPA 를 넘겨받음). DR 은 KEDA 가 없어 HPA

## 이벤트 사전 확장 — 임시 cron (PR 로만, #372)

정기 cron 은 두지 않는다. 이벤트·부하 테스트마다 시각을 정해 `k8s/overlays/aws-prod/kustomization.yaml` 의 `patches` 에 아래를 넣는 PR 을 만들고, **끝나면 지우는 PR** 을 만든다 (날짜 cron 은 지우지 않으면 매년 같은 날 다시 동작한다).

| 서비스 | 사전 확장 | max (base) | Round 6 실측 최대 (2026-12-14, 15,000 RPS) |
|---|---|---|---|
| event-service | 40 | 100 | 40 |
| user-service | 8 | 12 | 10 |
| point-command | 4 | 10 | 4 |
| point-query | 28 | 40 | 40 |

- node 상한(Karpenter `limits.cpu`): `general` 64 · `event` 400 vCPU — 위 max 까지 들어간다
- 시작 = 이벤트 10분 전, 끝 = 이벤트 종료 30분 후. 시작 시각 **전에** 머지·sync 가 끝나야 한다. 수요일 09:30~11:00 KST 는 Sync Window 라 prod 에 반영되지 않는다
- cron 형식은 `분 시 일 월 요일` (KST). 예: 1월 5일 14:50 → `50 14 5 1 *`

```yaml
  # [임시 — 끝나면 삭제, #<이슈>] <이벤트 이름> YYYY-MM-DD HH:MM~HH:MM KST
  - target: { kind: ScaledObject, name: event-service }
    patch: |-
      - { op: add, path: /spec/triggers/-, value: { type: cron, metadata: { timezone: Asia/Seoul, start: "<분 시 일 월 *>", end: "<분 시 일 월 *>", desiredReplicas: "40" } } }
  - target: { kind: ScaledObject, name: user-service }
    patch: |-
      - { op: add, path: /spec/triggers/-, value: { type: cron, metadata: { timezone: Asia/Seoul, start: "<분 시 일 월 *>", end: "<분 시 일 월 *>", desiredReplicas: "8" } } }
  - target: { kind: ScaledObject, name: point-command }
    patch: |-
      - { op: add, path: /spec/triggers/-, value: { type: cron, metadata: { timezone: Asia/Seoul, start: "<분 시 일 월 *>", end: "<분 시 일 월 *>", desiredReplicas: "4" } } }
  - target: { kind: ScaledObject, name: point-query }
    patch: |-
      - { op: add, path: /spec/triggers/-, value: { type: cron, metadata: { timezone: Asia/Seoul, start: "<분 시 일 월 *>", end: "<분 시 일 월 *>", desiredReplicas: "28" } } }
```
