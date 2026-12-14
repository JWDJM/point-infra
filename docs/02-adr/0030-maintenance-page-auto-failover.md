# ADR-0030: AWS 장애 때 점검 안내 페이지를 자동으로 보여 주고, 복구되면 자동으로 되돌린다
- 상태: Accepted · 날짜: 2026-12-13 KST
- 관련: ADR-0010 (DR 경로의 AWS 비의존성), ADR-0011 (승인 기반 Failover), ADR-0016 (DR DNS 전환), ADR-0003 (Pilot Light)
- 논의: #508 (2026-12-13 팀 합의). 이 결정으로 #345 (GCP 전환 중 경로를 먼저 붙이고 주소 전환 앞당기기)를 대체한다

## 맥락
- `alliwant.store` 를 AWS 로 보낼지 GCP 로 보낼지는 **GCS 에 있는 파일 하나의 내용**(`gs://point-platform-dr-dns-flag/dr-flag`)으로 정한다 (ADR-0016). Route 53 이 30초마다 이 파일을 읽어 `aws` 면 AWS ALB, 아니면 GCP 주소(`dr-ingress-ip`)를 돌려준다. 파일은 DR 담당자가 장애를 선언하고 승인자가 DR 워크플로를 승인해야만 `gcp` 로 바뀐다 (ADR-0011).
- 그래서 AWS 가 죽어도 이 파일이 바뀌기 전까지 주소는 죽은 AWS 를 가리킨다. GCP 도 평소에는 서버가 꺼져 있어(Pilot Light, ADR-0003) 보여 줄 화면이 없다.
- 2026-12-11 FIS 훈련 실측: 장애 시작 11:56 KST → GCP 서비스 접속 12:15 KST. **약 19분 동안 새로 들어온 사용자는 브라우저 접속 오류**만 봤다. DR 까지 가지 않는 짧은 장애에서도 같은 오류가 난다.
- 이미 사이트를 열어 둔 사용자는 프론트 점검 화면(`SystemGate` → `MaintenancePage`)이 처리한다. 문제는 **새로 접속하는 사용자**다.

## 결정
### 1. 주소를 정하는 규칙에 한 단계를 더 넣는다
1. GCS 파일이 `gcp` 인가? (DR 을 승인했는가) → **GCP 서비스** (지금과 같다)
2. 아니면 AWS ALB 가 응답하는가? (Route 53 이 ALB 를 직접 확인) → **AWS 서비스**
3. ALB 가 응답하지 않으면 → **점검 안내 페이지**

Route 53 구현: `alliwant.store` 의 Failover 레코드(Primary = 위 1번, GCS 파일 확인 / Secondary = GCP) 는 그대로 두고, Primary 가 가리키는 대상을 ALB 직접이 아니라 **별도 이름의 Failover 레코드 한 쌍**(Primary = ALB + ALB 확인 / Secondary = 점검 페이지)으로 바꾼다 (alias + 대상 상태 평가).

| 상황 | 사용자가 보는 화면 | 누가 바꾸나 |
|---|---|---|
| 평소 | AWS 서비스 | — |
| AWS 장애 (2~3분 뒤) | 점검 안내 페이지 | 자동 (Route 53 이 ALB 무응답 감지) |
| DR 없이 복구 | 다시 AWS 서비스 | 자동 (Route 53 이 ALB 응답 감지) |
| DR 승인 → GCP 준비 완료 | GCP 서비스 | 사람 (DR 워크플로가 GCS 파일을 `gcp` 로) |

- 점검 페이지로 잘못 넘어가도 화면만 바뀌고 데이터는 그대로다 → 자동이 안전하다. DB 승격처럼 되돌리기 어려운 GCP 전환만 사람이 결정한다 (**ADR-0011 유지**).
- DR 중에도 주소 전환 순서는 지금과 같다 (GCP 앱 준비 → 스모크 → 주소 전환). 그 사이 사용자는 점검 페이지를 본다.

### 2. 점검 페이지는 GCS 정적 페이지 + 항상 켜 둔 GCP HTTPS 로드밸런서 (`envs/gcp-dr-standby`)
- HTML 한 장, API 호출 없음, **60초마다 스스로 새로고침** → 주소가 AWS·GCP 로 돌아가면 사용자가 따로 조작하지 않아도 원래 사이트를 본다.
- 점검 페이지 전용 고정 IP 를 새로 만든다. DR 때 GKE Gateway 가 쓰는 `dr-ingress-ip` 와 분리한다.
- 인증서는 **이미 있는 `point-dr-cert` (#282, `alliwant.store`, Route 53 CNAME 으로 인증)를 재사용**한다. DNS 인증이라 평소 주소가 AWS 를 가리켜도 Google 이 자동 갱신한다. certmap 은 점검 페이지 전용으로 따로 만든다 (GKE Gateway 의 `point-dr-certmap` 과 분리 — 한 certmap 을 두 로드밸런서가 같이 써도 되는지 확인되지 않았다).
- 전부 GCP 안이라 AWS 장애와 무관하다 (ADR-0010).

### 3. ALB 보안그룹에 Route 53 확인용 IP 대역을 허용한다
지금 ALB 는 팀 IP·Google 모니터링 IP 만 허용한다. 빠뜨리면 평소에도 "응답 없음" 으로 판정돼 **사이트 전체가 점검 페이지로 넘어간다**. 그래서 구현 순서는 **점검 페이지 → ALB 보안그룹 → Route 53 레코드**(마지막)다.

## 고려한 대안
| 대안 | 장점 | 단점 | 기각/채택 |
|---|---|---|---|
| A. 그대로 둔다 | 변경 없음 | 장애~GCP 준비(약 19분) 동안 새 사용자는 접속 오류. 짧은 장애도 같음 | 기각 |
| B. #345 — GCP 경로를 먼저 붙이고 주소 전환을 앞당김 | 상시 비용 없음 | 장애~GCP 서버 생성(약 12분)은 못 덮음. 앱이 없을 때 GKE Gateway 응답 코드가 5xx 인지 불확실 | 기각 (본 결정이 같은 구간을 더 넓게 덮음) |
| C. ALB 상태로 GCP 서비스까지 자동 전환 | 사람 개입 없음 | GCP 가 아직 비어 있는 상태로 넘어가고, 잠깐의 흔들림에도 DB 승격까지 이어질 위험 | 기각 (ADR-0011) |
| D. 점검 페이지를 CloudFront + S3 | 비용 거의 0, 인증서 자동 | AWS 서비스 — DR 경로가 AWS 에 기대게 됨. 서울 리전 S3 면 리전 장애에 같이 죽음 | 기각 (ADR-0010) |
| E. 점검 페이지를 Firebase Hosting | 비용 거의 0, GCP 계열 | 인증서 갱신에 "A 레코드가 Firebase 를 가리킬 것" 이 필요 (공식 문서: *"To allow renewal, keep your `hosting-site` TXT record and your A records pointing to Firebase Hosting in place."* — firebase.google.com/docs/hosting/custom-domain). 평소 주소는 AWS → 약 90일 뒤 만료 → **실제 장애 때 인증서 오류**. 갱신 때마다 사이트를 Firebase 로 돌리면 분기마다 서비스를 내리는 셈 | 기각 |
| **F. GCS + 상시 GCP 로드밸런서 + 기존 DNS 인증 인증서** | 인증서 자동 갱신, 전부 GCP, 기존 Terraform(`gcp-dr-standby`)에 추가 | 상시 비용 (로드밸런서 전달 규칙 월 약 $18~20) | **채택** |
| G. F 의 로드밸런서를 DR 서비스용으로도 같이 씀 (GKE Gateway 대신 Terraform 로드밸런서 + standalone NEG) | 주소 재전환·새 로드밸런서 준비가 없어져 RTO 약 3~4분 단축 (12-11 실측: 주소 전환 2분 21초 + 로드밸런서·인증서 전파 약 1분 40초). 요금 차이 거의 없음 | 확정 사항인 GKE Gateway(ADR-0014·0015)를 바꿈. AWS 와 경로 관리 방식이 달라지고, 장애 때 백엔드 연결 단계가 하나 늘어남 | 보류 — 현재 RTO 약 19분 < 목표 30분. 필요해지면 별도 ADR |

## 결과
- (+) 장애 시작 후 약 2~3분부터 새 사용자는 접속 오류 대신 점검 안내를 본다. DR 없이 복구되면 사람 개입 없이 원래 사이트로 돌아간다.
- (+) GCP 전환(DR 발동)은 지금처럼 사람이 결정한다 — 데이터 위험이 있는 판단은 자동화하지 않는다.
- (−) RTO 는 줄지 않는다 (서비스 복구 시간은 그대로, 사용자가 오류를 보는 시간만 준다).
- (−) 상시 비용 월 약 $18~20 (정확한 단가는 GCP 가격 페이지 확인).
- (−) ALB 보안그룹에 Route 53 확인용 IP 대역이 추가된다 (이 대역은 ALB 확인 요청만 보낸다).
- (−) ALB 가 잠깐 느려져도 점검 페이지로 넘어갈 수 있다 → 확인 간격·실패 횟수로 조정한다.

## 후속 과제 (#508)
- [ ] 점검 페이지 HTML, GCS 버킷·백엔드 버킷·URL map·HTTPS 프록시·전달 규칙·고정 IP·certmap (`gcp-dr-standby`). 기존 `point-dr-cert` 를 새 certmap 에 넣을 수 있는지 plan·apply 로 확인 — 안 되면 같은 DNS 인증으로 인증서를 하나 더 만든다
- [ ] ALB 보안그룹에 Route 53 확인용 IP 대역 (`aws-prod`)
- [ ] Route 53: ALB 확인(경로·간격·실패 횟수), 점검 페이지 Failover 레코드 한 쌍, 기존 Primary 를 alias 로 교체 (`global/aws/dns`). 교체 뒤 GCS 파일로 GCP 전환이 그대로 되는지 확인
- [ ] 런북 §1(장애 판단 기준)·§4(DNS 전환) 반영
- [ ] 다음 FIS 훈련에서 KST 실측: FIS 시작 → 점검 페이지 표시 (목표 3분 이내) / DR 승인 → GCP 서비스 / (DR 없는 회차) FIS 종료 → AWS 자동 복귀
