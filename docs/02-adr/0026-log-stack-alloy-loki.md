# ADR-0026: AWS 로그 수집·저장을 Grafana Alloy + Loki(S3) 로 한다
- 상태: **Accepted** (승인: 2026-12-01 KST, PR #112 머지 — 구현 #113)
- 날짜: 2026-12-01 KST
- 대체: 없음 (`docs/05-operations/observability.md` 1장 Logs 행의 "Fluent Bit → CloudWatch Logs (AWS)" 를 바꾼다. 승인되면 문서를 갱신한다)
- 관련: ADR-0009 (Terraform / ArgoCD 역할 분리), ADR-0010 (DR 경로의 AWS 비의존성), ADR-0022 (monitoring 노드 풀), #9 (관측성 조사), #19 (관측성 도구 선정)
- 논의: #111
- 근거: 모니터링 스택 PoC (2026-11-30 ~ 12-01 KST, 실제 EKS 적용·검증 — 아래 "PoC 검증 결과")

## 맥락
- `observability.md` 의 로그 경로는 **Fluent Bit → CloudWatch Logs (AWS) / Cloud Logging (GCP)** 로 적혀 있지만 아직 구현되지 않았다
  (`implementation-status.md`: "kube-prometheus-stack·Fluent Bit·대시보드·알람 없음").
- 지표는 Prometheus(kube-prometheus-stack) + Grafana 로 정해져 있다. 대시보드와 알람은 Grafana·Alertmanager 에서 본다.
- 로그만 CloudWatch Logs 에 두면, 장애를 볼 때 **지표는 Grafana, 로그는 CloudWatch 콘솔(Logs Insights)** 로 화면과 쿼리 언어가 갈린다.
  #9 의 핵심 우려인 "파드·애플리케이션 내부 가시성" 을 한 화면에서 이어 보기 어렵다.
- #19 체크리스트 C 는 "선택이 `observability.md` 의 현재 스택을 바꾸면 ADR 제안 이슈로 올린다" 이다. 이 ADR 이 그 제안이다.

## 결정
**AWS(dev·prod) EKS 의 파드 로그는 Grafana Alloy(DaemonSet) 로 수집해 Loki 에 보내고, Loki 는 로그 본문과 인덱스를 S3 에 저장한다. 조회는 Grafana 에서 지표와 같은 화면으로 한다.**

| 계층 | 결정 | 비고 |
|---|---|---|
| 수집 | **Grafana Alloy** DaemonSet (노드마다 1개) | 노드의 `/var/log/pods` 를 읽기 전용으로 읽는다. 지표는 수집하지 않는다 (Prometheus 와 중복) |
| 저장 | **Loki** (S3) | 환경별 S3 버킷 1개. 권한은 Pod Identity (LBC·ESO 와 같은 방식). 보관 7일 (compactor) + S3 수명 주기 안전망 |
| 조회 | **Grafana** (Loki 데이터소스) | 지표 패널 옆에 로그 패널. LogQL |
| 배치 | monitoring 노드 풀 (ADR-0022) | Loki 는 `nodeSelector {workload: monitoring}` + toleration. Alloy 는 모든 노드 (`tolerations: Exists`) |
| 설치 | ArgoCD (ADR-0009) | S3 버킷·IAM·Pod Identity 는 Terraform. 버킷 이름에 계정 ID 가 들어가므로 Loki Application 의 버킷 값은 Terraform 이 넣는다 (#100 과 같은 이유) |
| GCP DR | **이 ADR 범위 밖** — `observability.md` 의 Cloud Logging 을 유지 | ADR-0010: DR 경로는 AWS(S3) 를 참조하지 않는다 |

### 라벨 규칙 (Loki 성능·비용의 핵심)
- 라벨은 값 종류가 적은 것만: `cluster`, `namespace`, `app`, `container`, `level`.
- `traceId` 는 라벨이 아니라 **structured metadata** 로 둔다 (요청마다 값이 달라 라벨로 쓰면 스트림이 폭증한다).
- 파드 이름·userId 등 값 종류가 많은 값은 라벨로 쓰지 않는다.
- 앱 로그는 JSON 한 줄(`LOGGING_STRUCTURED_FORMAT_CONSOLE=logstash`) 이어야 `level`·`traceId` 를 꺼낼 수 있다 → 앱 설정은 구현 이슈에서 앱 담당과 맞춘다.

## PoC 검증 결과
실제 EKS(1.37) 에 kube-prometheus-stack 94.2.2, Loki 7.7.0 (SingleBinary), Alloy 1.16.0 을 올려 확인했다.

| 항목 | 결과 |
|---|---|
| 수집 → 저장 | Alloy → Loki 전송 3,541건, **유실 0** (`loki_write_dropped_entries_total` 모든 사유 0), 응답 204 |
| S3 저장 (Pod Identity) | flush 후 chunk 104개가 S3 에 저장, 권한 오류 없음 |
| 검색 | Grafana Explore 에서 `{namespace="point", app="<서비스>"}` 와 `level` 라벨로 앱 JSON 로그 검색 |
| 자원 | **Alloy 노드당 42~50MiB** (limit 256Mi). Loki·Prometheus·Grafana 등 모니터링 파드 전체가 monitoring 노드 1대(`m7i-flex.large`)에 들어감 |
| 지표와 같은 화면 | 대시보드 한 장에 p95·5xx·보상 Stream 지표와 WARN/ERROR 로그 패널을 같이 배치 |

PoC 가 **검증하지 못한 것** (구현·운영 전 확인):
- 이벤트 피크의 로그량(GB/일)과 Loki 수집 한도(`ingestion_rate_mb`) 적정값
- `traceId` 로 요청 1건을 서비스 사이에서 따라가기 (앱 OpenTelemetry 필요 — #19 D)
- Loki 고가용성 (PoC 는 SingleBinary 1개, 로컬 디스크 emptyDir → 재시작 시 flush 전 로그 유실 가능)
- PII·금융 데이터 마스킹 규칙 (#19 B)
- CloudWatch Logs 대비 월 비용 비교 수치 (#19 A — 공식 가격표 기준으로 작성 필요)

## 고려한 대안

| 대안 | 장점 | 단점 | 기각 이유 |
|---|---|---|---|
| **A. Fluent Bit → CloudWatch Logs** (현재 문서) | 관리형 — 저장소 운영 없음. AWS 공식 add-on. Logs Insights | 지표(Grafana)와 화면·쿼리 언어가 갈림. 수집량(GB) 기준 과금이라 이벤트 피크 로그가 그대로 비용. Grafana 에서도 볼 수 있지만 Logs Insights 쿼리라 LogQL·라벨 연계가 안 됨 | 지표·로그를 한 화면에서 이어 보는 것이 #9 의 핵심 요구. PoC 에서 Loki 로 같은 일을 더 적은 구성으로 확인 |
| B. Fluent Bit → Loki | Fluent Bit 은 가볍고 널리 쓰임 | Loki 로 보내려면 출력 플러그인·라벨 설정을 따로 맞춰야 함. 나중에 트레이스(OTLP)까지 받으려면 수집기를 하나 더 둬야 함 | Alloy 하나로 로그 수집과 이후 OTLP 수신(Tempo)까지 같은 에이전트로 확장 가능 (#19 D) |
| C. OpenSearch | 전문(full-text) 검색이 강력 | 클러스터 운영·메모리 비용이 큼. 본문 전체 색인으로 저장량 증가 | 우리 로그 검색은 대부분 라벨(서비스·레벨) + traceId 로 충분. 운영 부담 대비 이득이 작음 |
| D. WhaTap (로그 포함) | APM·장애 감지가 한 제품 (#9 제안) | 벤더 종속, 비용. 로그 저장 위치·보관을 우리가 통제하기 어려움 | APM 채택 여부는 #19 에서 별도 결정. 이 ADR 은 로그 수집·저장만 다룬다 |

## 결과

**긍정**
- 지표·로그·알람을 Grafana 한 화면에서 본다. 대시보드 패널에서 같은 시간대 로그로 바로 이동할 수 있다.
- 로그 저장 비용이 수집량이 아니라 S3 저장량 + monitoring 노드 자원으로 바뀐다 (이벤트 피크 로그의 과금 방식이 달라짐).
- 수집기(Alloy) 하나로 이후 트레이스(OTLP → Tempo) 까지 확장할 수 있다.

**부정**
- Loki 를 우리가 운영한다 (버전 업그레이드, 수집 한도, compactor, 고가용성).
- 로컬 디스크가 없으면 flush 전 최근 로그를 잃을 수 있다 → prod 는 PVC(EBS CSI) 와 Loki 다중화 검토 필요.
- AWS 와 GCP DR 의 로그 저장소가 다르다 (Loki / Cloud Logging). DR 중에는 Cloud Logging 에서 본다.
- 라벨 규칙을 지키지 않으면(고카디널리티 라벨) Loki 성능이 급격히 나빠진다 → 위 라벨 규칙을 매니페스트 주석과 리뷰로 지킨다.

**후속 과제 (승인 후 별도 이슈)**
1. Terraform: 환경별 Loki S3 버킷, Loki·Grafana Pod Identity (Grafana 는 CloudWatch 읽기 — 관리형 지표용)
2. ArgoCD: kube-prometheus-stack, Loki, Alloy, redis-exporter Application 과 values (`k8s/argocd/aws-<env>/apps.yaml` 의 `TODO(#19)` 자리)
3. 앱 설정: JSON 구조화 로그, `http.server.requests` 히스토그램 (앱 담당과 협의)
4. `observability.md` 1장 Logs 행, `implementation-status.md`, `roadmap.md` 의 Fluent Bit 표기 갱신
5. prod: Loki 저장소(PVC)·다중화, 보관 기간(hot / archive) 확정
