// 01-event-read-ramp.js — 이벤트 때 몰리는 조회 트래픽 한계 찾기 (event read ramp test)
//
// 팀 목표 NFR-01 (docs/00-overview/requirements.md): 이벤트 피크 20,000 RPS =
//   point-query 13,200 (잔액·거래 내역) + event-service 6,600 (퀴즈 상태)  → 2 : 1
// 그래서 요청을 1/3 씩: 잔액 조회, 거래 내역 조회, 퀴즈 상태 조회.
// 부하를 단계적으로 올린다: 기본 100 → 200 → 300 → 500 → 750 → 1000 RPS, 단계마다 2분.
// 단계마다 결과를 따로 보여 주고, 한 단계에서 실패율이 1% 를 넘으면 자동으로 멈춘다 (prod 보호).
//
// 로그인은 테스트 대상이 아니다: 시작 전(setup) 에 테스트 계정으로 한 번씩 로그인해서
// access token 을 모아 두고(token pool), 잔액·내역 조회에 Authorization: Bearer <token> 으로 쓴다.
// access token 은 15분 뒤 만료 → 전체 테스트 길이를 14분 이하로 제한한다.
//
// PC 한 대에서는 약 1000 RPS 까지만 권장. 그 이상(2천·5천·1만·2만)은 AWS 안 EC2 부하 발생기가 필요하다.
//
// 실행 (load-test/k6 에서):
//   read -s -p "Test account password: " LT_PW && export LT_PW && echo
//   export BASE_URL=https://<prod 도메인>
//   k6 run 01-event-read-ramp.js
// 설정 (환경 변수):
//   BASE_URL      대상 주소 (필수, 예: https://<prod 도메인>)
//   LT_PW         테스트 계정 비밀번호 (필수, 파일에 적지 않는다)
//   STEPS         단계별 RPS, 쉼표로 (기본 100,200,300,500,750,1000)
//   STEP_SECONDS  단계 길이 초 (기본 120)
//   ACCOUNTS      token 을 받을 테스트 계정 수 (기본 50 — loadtest-001 ~ loadtest-050)
//   EVENT_ID      퀴즈 상태를 볼 이벤트 id (기본 evt-test)
//   CREATE_ACCOUNTS=1  시작 전에 계정을 만든다 (이미 있으면 409, 그대로 통과)
//   APIS          보낼 API, 쉼표로 (기본 balance,history,status). GCP DR 에는 event-service 가 없다 (ADR-0004)
//                 → APIS=balance,history
//   HOST_IP       BASE_URL 의 도메인을 이 IP 로 보낸다 (k6 hosts). DNS 를 바꾸지 않고 GCP DR Gateway 를 시험할 때.
//                 TLS SNI·Host 는 도메인 그대로라 인증서 검증도 그대로 된다
//
// 요약 화면은 k6 기본 요약을 쓴다. 결과 파일은 --summary-export 로 남긴다:
//   k6 run --summary-export results/01-<이름>.json 01-event-read-ramp.js
//   (외부 jslib.k6.io import 를 쓰지 않는다 — prod VPC DNS Firewall 이 허용 목록 밖 도메인을 막는다, #255)

import http from 'k6/http';
import exec from 'k6/execution';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';

// ---------- 설정 ----------
// prod 전용 (dev 는 최소 사양이라 RPS 를 올리면 어차피 전부 오류 — 보내지 않는다)
const BASE = __ENV.BASE_URL; // 예: https://<prod 도메인> — 레포가 public 이라 도메인을 코드에 쓰지 않는다
if (!BASE) throw new Error('Set BASE_URL (e.g. https://<prod domain>)');

const PASSWORD = __ENV.LT_PW;
if (!PASSWORD) throw new Error('Set LT_PW to the test account password');

const STEPS = (__ENV.STEPS || '100,200,300,500,750,1000').split(',').map(Number);
const STEP_SECONDS = Number(__ENV.STEP_SECONDS || 120);
const RAMP_SECONDS = 15; // 다음 단계로 올라가는 데 쓰는 시간 (나머지는 그 단계 유지)
const ACCOUNTS = Number(__ENV.ACCOUNTS || 50);
const EVENT_ID = __ENV.EVENT_ID || 'evt-test';
const CREATE = __ENV.CREATE_ACCOUNTS === '1';
const KNOWN_APIS = ['balance', 'history', 'status'];
const APIS = (__ENV.APIS || KNOWN_APIS.join(',')).split(',').map((a) => a.trim()).filter(Boolean);
for (const api of APIS) {
  if (!KNOWN_APIS.includes(api)) throw new Error(`Unknown API in APIS: ${api} (use ${KNOWN_APIS.join(',')})`);
}
const HOST_IP = __ENV.HOST_IP;
const HOSTNAME = BASE.replace(/^https?:\/\//, '').split('/')[0].split(':')[0];
const JSON_REQ = { headers: { 'Content-Type': 'application/json' }, timeout: '10s' };

// access token 수명 15분 → 테스트가 그보다 길면 중간부터 전부 401 이 된다
const TOTAL_SECONDS = STEPS.length * STEP_SECONDS;
if (TOTAL_SECONDS > 14 * 60) {
  throw new Error(`Test would run ${TOTAL_SECONDS}s; keep it at 840s (14 min) or less because access tokens expire after 15 min`);
}

// ---------- 집계 (custom metrics) ----------
// 모든 값에 step(그 순간의 단계 RPS) 와 api(balance / history / status) 태그가 붙는다
const readOk = new Counter('read_ok');            // 200
const read4xx = new Counter('read_4xx');          // 401 이면 token 문제
const read5xx = new Counter('read_5xx');
const readNoAnswer = new Counter('read_no_answer'); // 10초 안에 응답 없음
const readFailed = new Rate('read_failed');       // 200 이 아닌 비율 (자동 중단 기준)
const readTime = new Trend('read_time', true);    // 응답 시간

// ---------- 단계 → k6 stages ----------
const stages = [];
for (const rate of STEPS) {
  stages.push({ target: rate, duration: `${RAMP_SECONDS}s` });
  stages.push({ target: rate, duration: `${STEP_SECONDS - RAMP_SECONDS}s` });
}

// 단계별 결과를 요약에 보이게 하는 기준 (threshold)
// - read_failed{step:N} 가 1% 를 넘으면 테스트 중단 (NFR: 에러 < 0.1% 이지만 중단은 여유 있게)
// - read_time{step:N,api:X} 는 기록만 (항상 통과) — 요약에 단계·API 별 p95 를 보이기 위해
const thresholds = {};
for (const rate of STEPS) {
  thresholds[`read_failed{step:${rate}}`] = [{ threshold: 'rate<0.01', abortOnFail: true, delayAbortEval: '30s' }];
  for (const api of APIS) {
    thresholds[`read_time{step:${rate},api:${api}}`] = ['p(95)>=0'];
  }
}

export const options = {
  setupTimeout: '5m',
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    event_read_ramp: {
      executor: 'ramping-arrival-rate',
      startRate: STEPS[0],
      timeUnit: '1s',
      stages,
      preAllocatedVUs: 200,
      maxVUs: 2000, // 필요 VU = RPS × 응답 시간. 모자라면 dropped_iterations 로 보인다
    },
  },
  thresholds,
  // HOST_IP 가 있으면 도메인 이름 풀이 대신 이 IP 로 접속한다
  ...(HOST_IP ? { hosts: { [HOSTNAME]: HOST_IP } } : {}),
};

// ---------- 도우미 ----------
function email(i) {
  return `loadtest-${String(i).padStart(3, '0')}@example.com`;
}

function currentStep() {
  const elapsed = Date.now() - exec.scenario.startTime;
  const index = Math.min(Math.floor(elapsed / (STEP_SECONDS * 1000)), STEPS.length - 1);
  return String(STEPS[index]);
}

// ---------- 시작 전 1번: 계정 준비 + token 모으기 ----------
export function setup() {
  if (CREATE) {
    for (let i = 1; i <= ACCOUNTS; i++) {
      const res = http.post(
        `${BASE}/api/auth/signup`,
        JSON.stringify({ email: email(i), password: PASSWORD, name: `loadtest ${i}` }),
        JSON_REQ
      );
      if (res.status !== 201 && res.status !== 409) {
        throw new Error(`signup ${email(i)} failed with status ${res.status}: ${res.body}`);
      }
    }
  }
  // 한 계정씩 차례로 로그인 (동시에 하지 않음 → 로그인에 부하를 주지 않는다)
  const tokens = [];
  for (let i = 1; i <= ACCOUNTS; i++) {
    const res = http.post(
      `${BASE}/api/auth/login`,
      JSON.stringify({ email: email(i), password: PASSWORD }),
      JSON_REQ
    );
    if (res.status !== 200) {
      throw new Error(
        `login ${email(i)} failed with status ${res.status} (${res.body}). ` +
        'Run once with CREATE_ACCOUNTS=1 to create the accounts.'
      );
    }
    tokens.push(res.json('data.accessToken'));
  }
  return { tokens };
}

// ---------- 요청: APIS 에 있는 API 를 같은 비율로 (기본: 잔액 · 거래 내역 · 퀴즈 상태 1/3 씩) ----------
function read(api, step, token) {
  const tags = { step, api };
  const params = { timeout: '10s', tags };
  if (api === 'balance' || api === 'history') {
    params.headers = { Authorization: `Bearer ${token}` };
  }
  const url = {
    balance: `${BASE}/api/points/balance`,
    history: `${BASE}/api/points/history`,
    status: `${BASE}/api/events/${EVENT_ID}/status`, // 로그인 필요 없음
  }[api];

  const res = http.get(url, params);
  readTime.add(res.timings.duration, tags);
  readFailed.add(res.status !== 200, tags);
  if (res.status === 0) readNoAnswer.add(1, tags);
  else if (res.status === 200) readOk.add(1, tags);
  else if (res.status >= 500) read5xx.add(1, tags);
  else read4xx.add(1, tags);
  check(res, { 'read succeeded': (r) => r.status === 200 }, tags);
}

export default function (data) {
  const step = currentStep();
  const token = data.tokens[Math.floor(Math.random() * data.tokens.length)];
  read(APIS[Math.floor(Math.random() * APIS.length)], step, token);
}
