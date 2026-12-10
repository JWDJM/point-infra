// 02-login-ramp.js — 로그인 한계 찾기 (login capacity ramp test)
//
// 부하를 단계적으로 올린다: 기본 10 → 20 → 30 → 40 → 50 → 60 → 80 → 100 logins/s, 단계마다 3분.
// 단계마다 결과를 따로 보여 주고, 한 단계에서 실패율이 5% 를 넘으면 테스트를 자동으로 멈춘다 (prod 보호).
// 요청 구성은 login-heavy.js 와 같다: 95% 로그인, 5% 무작위 요청 (비교 가능하게).
//
// 실행 (load-test/k6 에서 — 결과 파일이 load-test/k6/results/ 에 저장된다):
//   read -s -p "Test account password: " LT_PW && export LT_PW && echo
//   export BASE_URL=https://<prod 도메인>
//   k6 run 02-login-ramp.js
// 설정 (환경 변수):
//   BASE_URL      대상 주소 (필수, 예: https://<prod 도메인>)
//   LT_PW         테스트 계정 비밀번호 (필수, 파일에 적지 않는다)
//   STEPS         단계별 logins/s, 쉼표로 (기본 10,20,30,40,50,60,80,100)
//   STEP_SECONDS  단계 길이 초 (기본 180)
//   ACCOUNTS      테스트 계정 수 (기본 50 — loadtest-001 ~ loadtest-050)
//   PROBE_PCT     무작위 요청 비율 % (기본 5)
//   CREATE_ACCOUNTS=1  시작 전에 계정을 만든다 (이미 있으면 409, 그대로 통과)

import http from 'k6/http';
import exec from 'k6/execution';
import { check } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.1.0/index.js';

// ---------- 설정 ----------
// prod 전용 (dev 는 최소 사양이라 RPS 를 올리면 어차피 전부 오류 — 보내지 않는다)
const BASE = __ENV.BASE_URL; // 예: https://<prod 도메인> — 레포가 public 이라 도메인을 코드에 쓰지 않는다
if (!BASE) throw new Error('Set BASE_URL (e.g. https://<prod domain>)');

const PASSWORD = __ENV.LT_PW;
if (!PASSWORD) throw new Error('Set LT_PW to the test account password');

const STEPS = (__ENV.STEPS || '10,20,30,40,50,60,80,100').split(',').map(Number);
const STEP_SECONDS = Number(__ENV.STEP_SECONDS || 180);
const RAMP_SECONDS = 15; // 다음 단계로 올라가는 데 쓰는 시간 (나머지는 그 단계 유지)
const ACCOUNTS = Number(__ENV.ACCOUNTS || 50);
const PROBE_PCT = Number(__ENV.PROBE_PCT || 5);
const CREATE = __ENV.CREATE_ACCOUNTS === '1';
const JSON_REQ = { headers: { 'Content-Type': 'application/json' }, timeout: '10s' };

// ---------- 집계 (custom metrics) ----------
// 모든 값에 step 태그(그 순간의 단계 logins/s)가 붙는다 → 요약에서 단계별로 나뉘어 보인다
const loginOk = new Counter('login_ok');
const loginRejected = new Counter('login_rejected_4xx');
const login5xx = new Counter('login_5xx');
const loginNoAnswer = new Counter('login_no_answer');
const loginFailed = new Rate('login_failed'); // 200 이 아닌 로그인 비율 (자동 중단 기준)
const loginTime = new Trend('login_time', true);
const probeAsExpected = new Counter('probe_as_expected');
const probeUnexpected = new Counter('probe_unexpected');

// ---------- 단계 → k6 stages ----------
// ramping-arrival-rate: 각 단계마다 RAMP_SECONDS 동안 올리고, 나머지 시간은 그 값 유지
const stages = [];
for (const rate of STEPS) {
  stages.push({ target: rate, duration: `${RAMP_SECONDS}s` });
  stages.push({ target: rate, duration: `${STEP_SECONDS - RAMP_SECONDS}s` });
}

// 단계별 결과를 요약에 보이게 하는 기준 (threshold).
// - login_failed{step:N} 가 5% 를 넘으면 테스트 중단 (그 단계에서 깨졌다는 뜻)
// - login_time{step:N} 은 기록만 (항상 통과하는 기준) — 요약에 단계별 p95 를 보이기 위해
const thresholds = {};
for (const rate of STEPS) {
  thresholds[`login_failed{step:${rate}}`] = [{ threshold: 'rate<0.05', abortOnFail: true, delayAbortEval: '30s' }];
  thresholds[`login_time{step:${rate}}`] = ['p(95)>=0'];
  thresholds[`login_ok{step:${rate}}`] = ['count>=0'];
}

export const options = {
  setupTimeout: '5m',
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    login_ramp: {
      executor: 'ramping-arrival-rate',
      startRate: STEPS[0],
      timeUnit: '1s',
      stages,
      preAllocatedVUs: 100,
      maxVUs: 1000, // 필요 VU = RPS × 응답 시간. 모자라면 dropped_iterations 로 보인다
    },
  },
  thresholds,
};

// ---------- 도우미 ----------
function email(i) {
  return `loadtest-${String(i).padStart(3, '0')}@example.com`;
}

// 지금이 몇 번째 단계인지 → 그 단계의 logins/s (태그 값)
function currentStep() {
  const elapsed = Date.now() - exec.scenario.startTime;
  const index = Math.min(Math.floor(elapsed / (STEP_SECONDS * 1000)), STEPS.length - 1);
  return String(STEPS[index]);
}

// ---------- 시작 전 1번 ----------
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
  const res = http.post(
    `${BASE}/api/auth/login`,
    JSON.stringify({ email: email(1), password: PASSWORD }),
    JSON_REQ
  );
  if (res.status !== 200) {
    throw new Error(
      `test login failed with status ${res.status} (${res.body}): accounts missing or wrong password. ` +
      'Run once with CREATE_ACCOUNTS=1 to create them.'
    );
  }
}

// ---------- 요청 ----------
function login(step) {
  const i = 1 + Math.floor(Math.random() * ACCOUNTS);
  const tags = { step };
  const res = http.post(
    `${BASE}/api/auth/login`,
    JSON.stringify({ email: email(i), password: PASSWORD }),
    Object.assign({}, JSON_REQ, { tags })
  );
  loginTime.add(res.timings.duration, tags);
  loginFailed.add(res.status !== 200, tags);
  if (res.status === 0) loginNoAnswer.add(1, tags);
  else if (res.status === 200) loginOk.add(1, tags);
  else if (res.status >= 500) login5xx.add(1, tags);
  else loginRejected.add(1, tags);
  check(res, { 'login succeeded': (r) => r.status === 200 }, tags);
}

function probe(step) {
  const tags = { step };
  const roll = Math.random();
  let res;
  let expected;
  if (roll < 0.34) {
    res = http.get(`${BASE}/api/events/evt-test/status`, { timeout: '10s', tags });
    expected = 200;
  } else if (roll < 0.67) {
    res = http.get(`${BASE}/api/points/balance`, { timeout: '10s', tags });
    expected = 401;
  } else {
    res = http.post(`${BASE}/api/events/evt-test/answers`, JSON.stringify({ answer: 'x' }),
      Object.assign({}, JSON_REQ, { tags }));
    expected = 401;
  }
  if (res.status === expected) probeAsExpected.add(1, tags);
  else probeUnexpected.add(1, tags);
}

export default function () {
  const step = currentStep();
  if (Math.random() * 100 < PROBE_PCT) probe(step);
  else login(step);
}

// ---------- 끝나고 1번: 화면 요약 + 파일 저장 ----------
// 결과 파일: 실행한 폴더의 results/ 아래 (예: results/02-login-ramp-prod-2026-12-09T08-00-00.json)
export function handleSummary(data) {
  const stamp = new Date().toISOString().slice(0, 19).replace(/:/g, '-');
  return {
    stdout: textSummary(data, { indent: ' ', enableColors: true }),
    [`results/02-login-ramp-prod-${stamp}.json`]: JSON.stringify(data, null, 2),
  };
}
