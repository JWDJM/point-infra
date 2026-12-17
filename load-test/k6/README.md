# k6 부하 테스트 (prod)

목표: NFR-01 이벤트 피크 20,000 RPS (`docs/00-overview/requirements.md`), 단계 검증은 #372.
모두 **JWT** 로 동작한다 (테스트 계정으로 로그인 → `Authorization: Bearer`). `s2-event-spike.js` · `s3-duplicate.js` 는 옛 `X-User-Id` 방식이라 지금은 전부 401 — 참고용 (#17).

| Script | 목적 | 부하 |
|---|---|---|
| `00-create-accounts.js` | 테스트 계정 일괄 생성 (`loadtest-001@example.com` …). 한 번만 | 초당 `RATE`(기본 10) 가입 |
| `01-event-read-ramp.js` | 조회 단계 한계 — 잔액 · 거래 내역 · 퀴즈 상태 1/3 씩 (point-query 2 : event-service 1) | `STEPS` RPS 단계 (기본 100 → 1000), token 은 setup 에서 50개. GCP DR: `APIS=balance,history` + `HOST_IP=<DR Gateway IP>` (DNS 그대로). 결과 파일은 `--summary-export` |
| `02-login-ramp.js` | 로그인 처리량 한계 (bcrypt CPU) — 95% 로그인 + 5% probe | 10 → 100 logins/s, 단계 3분 |
| `03-event-day.js` | 이벤트 참여 — 90% 미리 로그인 + 10% 그때 로그인, 정답 1번 + 조회 | `USERS` 명, 기본 8분 |
| `04-event-timeline.js` | **이벤트 하루를 시간 순서로** — 로그인 몰림 → 이벤트(정답 + 홈 화면 2초마다 3건) | `TARGET_RPS`, 20분 |

## 공통

```bash
cd load-test/k6
export BASE_URL=https://<prod 도메인>
read -s -p "Test account password: " LT_PW && export LT_PW && echo   # 파일·기록에 남기지 않는다
```

- 결과 summary JSON 은 `k6 run --summary-export results/<이름>.json` 으로 남긴다 (`results/` 는 git 에 올라가지 않음). 외부 `jslib.k6.io` import 는 쓰지 않는다 — prod VPC DNS Firewall 이 막는다 (#255·#372)
- prod 전용. dev 는 최소 사양이라 보내지 않는다
- 정답 제출(03 · 04)이 당첨되면 prod 원장(`point_ledger`)에 테스트 계정 적립이 남는다 (append-only)
- 이벤트(03 · 04)는 실행마다 **새 eventId** 로 만든다 — 런북 `docs/05-operations/runbooks/event-day.md` D-1 (관리자 API, 사람)

## 어디서 돌리나

| 부하 | 실행 위치 |
|---|---|
| ~2,000 RPS | PC 한 대 (2026-12-10: 2,000 RPS 에서 VU 2000 소진 · `dropped_iterations` 6,142) |
| 5,000 ~ 20,000 RPS | **EC2 부하 발생기** (`modules/aws/load-generator`, #375) — 접속·허용 IP 절차는 `docs/04-infrastructure/terraform-guide.md` "부하 발생기" |

## 04-event-timeline.js — 시간표

| 실행 후 | 예 (13:20 시작) | 사용자 행동 | 인프라 |
|---|---|---|---|
| 0~5분 | 13:20~13:25 | 15% 가 조금씩 로그인 → 대기 화면(퀴즈 상태 10초마다) | 평소 |
| 5~10분 | 13:25~13:30 | 80% 로그인 (몰림) | KEDA cron 사전 확장 |
| 10~20분 | 13:30~13:40 | 늦은 로그인 5%(처음 2분). 전원 정답 1번(처음 1분, 10% 오답) → 홈 화면 2초마다 잔액·거래 내역·퀴즈 상태 | 이벤트 |

- 사용자 1명 = 2초마다 3건 = 1.5 RPS (NFR-01 가정) → 사용자 수 = `TARGET_RPS ÷ 1.5`
- 20분이라 access token(15분)을 넘는다 → refresh 쿠키로 갱신 (`POST /api/auth/refresh`). k6 는 기본으로 iteration 마다 cookie 를 지우므로 `noCookiesReset: true` 로 유지한다 (#372)

| `TARGET_RPS` (전체) | 사용자 = 계정 | 로그인 몰림 /s | 정답 제출 /s (처음 1분) | EC2 2대 나누기 (대당) |
|---|---|---|---|---|
| 5,000 | 3,334 | 약 9 | 약 56 | `TARGET_RPS=2500` × 2 |
| 7,000 | 4,667 | 약 12 | 약 78 | `TARGET_RPS=3500` × 2 |
| 10,000 | 6,667 | 약 18 | 약 111 | `TARGET_RPS=5000` × 2 |
| 15,000 | 10,000 | 약 27 | 약 167 | `TARGET_RPS=7500` × 2 |
| 20,000 | 13,334 | 약 36 | 약 222 | `TARGET_RPS=10000` × 2 |

### EC2 2대로 실행 (예: 1만 RPS, 13:20 시작)

```bash
# 계정 (한 번, 아무 한 대에서) — 필요한 만큼만
FROM=51 TO=6667 RATE=20 k6 run 00-create-accounts.js

# 두 대 모두: 이벤트 정답
read -s -p "Quiz answer: " QUIZ_ANSWER && export QUIZ_ANSWER && echo

# 1번 서버 — 계정 1 ~ 3334
sleep $(( $(date -d '13:20' +%s) - $(date +%s) )) && \
  EVENT_ID=<새 id> TARGET_RPS=5000 ACCOUNT_FROM=1 k6 run --summary-export results/04-s1.json 04-event-timeline.js
# 2번 서버 — 계정 3335 ~ 6667
sleep $(( $(date -d '13:20' +%s) - $(date +%s) )) && \
  EVENT_ID=<새 id> TARGET_RPS=5000 ACCOUNT_FROM=3335 k6 run --summary-export results/04-s2.json 04-event-timeline.js
```

- 두 대의 `ACCOUNT_FROM` 이 겹치지 않게 (겹치면 같은 계정이 두 번 정답 → 409)
- 서버 시각은 KST (`TZ=Asia/Seoul`). `sleep` 으로 두 대를 같은 시각에 시작
- 결과는 두 대의 summary 를 더해서 본다

### 부하 중 DR 전환 (예: 1,000 RPS, 60분)

AWS FIS 로 리전 장애를 만든 상태에서 GCP 로 전환하고, 그동안 같은 부하를 계속 보낸다. DR 절차는 `docs/06-disaster-recovery/dr-runbook.md` §0-6.

- **실행 위치는 PC.** prod VPC 안의 EC2 부하 발생기는 FIS 가 subnet 째로 끊는다. 60분 동안 도니 절전을 끈다
- 시작 전 WAF `rate_limit` 을 `count` 로 바꾸는 PR 을 먼저 merge 한다 (IP 당 5분 2,000건). 끝나면 `block` 으로 원복
- 이벤트는 k6 종료 뒤까지 열려 있게 만든다

```bash
EVENT_ID=<새 id> TARGET_RPS=1000 EVENT_SECONDS=3000 ANSWER_WINDOW=300 ABORT_FAIL_PCT=0 MINUTE_STATS=1 \
  k6 run --dns "ttl=30s" --summary-export results/04-dr-1000.json 04-event-timeline.js
```

| 설정 | 이유 |
|---|---|
| `EVENT_SECONDS=3000` | 로그인 10분 + 이벤트 50분. 전환(약 20분) 뒤 GCP 를 20분 이상 본다 |
| `ANSWER_WINDOW=300` | 정답 제출(쓰기)이 들어오는 중에 FIS 를 시작해야 RPO 를 볼 수 있다 |
| `ABORT_FAIL_PCT=0` | 장애 중 실패로 k6 가 멈추지 않게. **중단은 사람이 Ctrl+C** |
| `MINUTE_STATS=1` | 분 단위 실패율·응답 시간(`{minute:NNN}` = 실행 후 분) + 1번 VU 의 `DOWN`/`UP` 시각 로그 |
| `--dns "ttl=30s"` | k6 기본은 DNS 를 5분 기억해 GCP 전환을 늦게 따라간다 |

- 전환 뒤 이벤트 API 의 503 `EVENT_MAINTENANCE` 는 정상(ADR-0004)이라 `api_failed` 에 넣지 않고 `event_maintenance` 로 센다

## 함께 볼 Grafana

메인 대시보드(②입구 · ③서비스 · ④용량) + Point / DB(Hikari · RDS) — 단계마다 같은 tile 을 캡처한다.
결과 기록: `load-test/results/YYYYMMDD-<scenario>.md` (test-strategy §3).
