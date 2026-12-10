// 03-event-day.js — 이벤트 당일 재현: 이미 로그인한 90% 는 이벤트 참여, 나머지 10% 는 그때 로그인 (event day scenario)
//
// 상황 (기본값 기준, 참여자 1000명):
//   - 이벤트 시작 시점에 900명(90%)은 이미 로그인한 상태 → 시작 전(setup)에 미리 로그인해 token 을 받아 둔다
//   - 100명(10%)은 시작 후 처음 2분 동안 아무 때나 로그인 → 로그인이 끝나면 똑같이 이벤트 참여
//   - 참여자 한 명(= VU 하나)의 행동을 반복: 퀴즈 상태 조회 → (아직 안 냈고 자기 차례면) 정답 제출 1번 → 잔액 또는 거래 내역 조회 → 잠깐 쉼
//   - 정답 제출은 사람마다 1번 (두 번째는 409). 처음 1분 안에 대부분 제출하도록 퍼뜨린다 (시작 직후 몰림 재현)
//
// 전제 (사람이 먼저):
//   1) 계정 USERS 개 — 00-create-accounts.js (loadtest-001 ~ loadtest-1000)
//   2) 이 테스트 전용 새 이벤트 — 런북 event-day.md D-1 의 관리자 API 로 생성 (eventId 는 매번 새로, 정답·재고를 정해서)
//      같은 eventId 를 다시 쓰면 전원 409(중복)라 의미가 없다
//   3) 이벤트처럼 미리 확장된 상태를 보려면 KEDA cron 시간 안에서 돌린다 (event-service 40 · user-service 4)
//
// 쓰기 주의: 당첨(202)되면 보상 Stream → point-command 가 prod 원장(point_ledger)에 테스트 계정 적립을 쓴다 (append-only, 지울 수 없음)
//
// 실행 (load-test/k6 에서):
//   read -s -p "Test account password: " LT_PW && export LT_PW && echo
//   export BASE_URL=https://<prod 도메인>
//   read -s -p "Quiz answer: " QUIZ_ANSWER && export QUIZ_ANSWER && echo
//   EVENT_ID=evt-lt-1210a k6 run 03-event-day.js
// 설정 (환경 변수):
//   BASE_URL      대상 주소 (필수, 예: https://<prod 도메인>)
//   LT_PW          테스트 계정 비밀번호 (필수)
//   EVENT_ID       이 테스트용으로 새로 만든 이벤트 id (필수)
//   QUIZ_ANSWER    그 이벤트의 정답 (필수 — 오답이면 재고 차감 경로를 타지 않는다)
//   USERS          참여자 수 = 계정 수 (기본 1000)
//   PRELOGIN_PCT   미리 로그인한 비율 % (기본 90)
//   LOGIN_WINDOW   나머지가 로그인하는 구간 초 (기본 120)
//   ANSWER_WINDOW  정답 제출을 퍼뜨리는 구간 초 (기본 60)
//   WRONG_PCT      일부러 오답을 내는 비율 % (기본 10 — 422 경로)
//   THINK          행동 사이 쉬는 초, ±50% 무작위 (기본 2)
//   DURATION       테스트 길이 (기본 8m, 최대 12m — token 수명 15분)
//
// 대략의 부하: 참여자 1명이 THINK 초마다 요청 2개 → 1000명 · THINK 2 이면 약 1000 RPS
//   (status 약 50% · balance/history 약 50% · answer 는 처음 1분에 1000건 · login 은 처음 2분에 100건)

import http from 'k6/http';
import exec from 'k6/execution';
import { check, sleep } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.1.0/index.js';

// ---------- 설정 ----------
// prod 전용 (dev 는 최소 사양이라 보내지 않는다)
const BASE = __ENV.BASE_URL; // 예: https://<prod 도메인> — 레포가 public 이라 도메인을 코드에 쓰지 않는다
if (!BASE) throw new Error('Set BASE_URL (e.g. https://<prod domain>)');

const PASSWORD = __ENV.LT_PW;
const EVENT_ID = __ENV.EVENT_ID;
const ANSWER = __ENV.QUIZ_ANSWER;
if (!PASSWORD) throw new Error('Set LT_PW to the test account password');
if (!EVENT_ID) throw new Error('Set EVENT_ID to a NEW event created for this run (runbook event-day.md D-1)');
if (!ANSWER) throw new Error('Set QUIZ_ANSWER to that event\'s answer');

const USERS = Number(__ENV.USERS || 1000);
const PRELOGIN = Math.floor(USERS * Number(__ENV.PRELOGIN_PCT || 90) / 100);
const LOGIN_WINDOW = Number(__ENV.LOGIN_WINDOW || 120);
const ANSWER_WINDOW = Number(__ENV.ANSWER_WINDOW || 60);
const WRONG_PCT = Number(__ENV.WRONG_PCT || 10);
const THINK = Number(__ENV.THINK || 2);
const DURATION = __ENV.DURATION || '8m';

const durationSeconds = (() => {
  const m = DURATION.match(/^(\d+)(s|m)$/);
  if (!m) throw new Error('DURATION must look like 8m or 480s');
  return Number(m[1]) * (m[2] === 'm' ? 60 : 1);
})();
// 미리 받은 token 은 15분 뒤 만료 — setup(약 1분) + 테스트가 그 안에 끝나야 한다
if (durationSeconds > 12 * 60) throw new Error('Keep DURATION at 12m or less (access tokens expire after 15 min)');

const JSON_HEADERS = { 'Content-Type': 'application/json' };

// 정답 제출의 4xx(409 중복 · 410 마감 · 422 오답)는 정상 업무 응답 → http_req_failed 에 넣지 않는다
http.setResponseCallback(http.expectedStatuses({ min: 200, max: 299 }, 409, 410, 422));

// ---------- 집계 (custom metrics) ----------
// api 태그: login · status · answer · balance · history
const apiTime = new Trend('api_time', true);
const apiFailed = new Rate('api_failed');          // 무응답 · 5xx · (answer 외) 200 아닌 응답 비율 — 자동 중단 기준
const noAnswer = new Counter('no_answer');         // 10초 안에 응답 없음
const server5xx = new Counter('server_5xx');
const loginOk = new Counter('late_login_ok');
const loginFail = new Counter('late_login_failed');
const answerWin = new Counter('answer_202_win');
const answerLose = new Counter('answer_200_sold_out');
const answerWrong = new Counter('answer_422_wrong');
const answerDup = new Counter('answer_409_duplicate');
const answerClosed = new Counter('answer_410_closed');
const answerOther = new Counter('answer_other');   // 401 등 — token 문제

const thresholds = {
  // 처음 1분은 기다렸다가, 실패(무응답·5xx 등)가 5% 를 넘으면 중단 (prod 보호)
  api_failed: [{ threshold: 'rate<0.05', abortOnFail: true, delayAbortEval: '60s' }],
};
for (const api of ['login', 'status', 'answer', 'balance', 'history']) {
  thresholds[`api_time{api:${api}}`] = ['p(95)>=0']; // 기록만 — 요약에 API 별 p95 를 보이기 위해
  thresholds[`api_failed{api:${api}}`] = ['rate>=0'];
}

export const options = {
  setupTimeout: '5m',
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    event_day: {
      executor: 'constant-vus', // VU 하나 = 참여자 한 명 (계정 하나)
      vus: USERS,
      duration: DURATION,
    },
  },
  thresholds,
};

// ---------- 도우미 ----------
function email(i) {
  return `loadtest-${String(i).padStart(3, '0')}@example.com`;
}

function think() {
  sleep(THINK * (0.5 + Math.random())); // THINK ±50%
}

function record(api, res, failed) {
  const tags = { api };
  apiTime.add(res.timings.duration, tags);
  apiFailed.add(failed, tags);
  if (res.status === 0) noAnswer.add(1, tags);
  else if (res.status >= 500) server5xx.add(1, tags);
}

function login(i) {
  const res = http.post(`${BASE}/api/auth/login`, JSON.stringify({ email: email(i), password: PASSWORD }),
    { headers: JSON_HEADERS, timeout: '10s', tags: { api: 'login' } });
  record('login', res, res.status !== 200);
  check(res, { 'login succeeded': (r) => r.status === 200 }, { api: 'login' });
  return res.status === 200 ? res.json('data.accessToken') : null;
}

function get(api, url, token) {
  const params = { timeout: '10s', tags: { api } };
  if (token) params.headers = { Authorization: `Bearer ${token}` };
  const res = http.get(url, params);
  record(api, res, res.status !== 200);
  return res;
}

function submitAnswer(token, answer) {
  const res = http.post(`${BASE}/api/events/${EVENT_ID}/answers`, JSON.stringify({ answer }),
    { headers: Object.assign({ Authorization: `Bearer ${token}` }, JSON_HEADERS), timeout: '10s', tags: { api: 'answer' } });
  record('answer', res, res.status === 0 || res.status >= 500);
  if (res.status === 202) answerWin.add(1);
  else if (res.status === 200) answerLose.add(1);
  else if (res.status === 422) answerWrong.add(1);
  else if (res.status === 409) answerDup.add(1);
  else if (res.status === 410) answerClosed.add(1);
  else answerOther.add(1);
}

// ---------- 시작 전 1번: 90% 미리 로그인 ----------
// 25명씩 묶어서 동시에 (900명 ≈ 36묶음). 이벤트 전 "이미 로그인해 있던" 상태를 만드는 준비라 측정하지 않는다
export function setup() {
  const status = http.get(`${BASE}/api/events/${EVENT_ID}/status`, { timeout: '10s' });
  if (status.status !== 200) throw new Error(`event ${EVENT_ID} status -> ${status.status} ${status.body}`);
  console.log(`event ${EVENT_ID}: ${status.body}`);

  const tokens = [];
  let failed = 0;
  for (let start = 1; start <= PRELOGIN; start += 25) {
    const batch = [];
    for (let i = start; i < Math.min(start + 25, PRELOGIN + 1); i++) {
      batch.push(['POST', `${BASE}/api/auth/login`, JSON.stringify({ email: email(i), password: PASSWORD }),
        { headers: JSON_HEADERS, timeout: '30s' }]);
    }
    for (const res of http.batch(batch)) {
      if (res.status === 200) tokens.push(res.json('data.accessToken'));
      else { tokens.push(null); failed++; }
    }
  }
  if (failed > PRELOGIN * 0.01) {
    throw new Error(`${failed}/${PRELOGIN} pre-logins failed — accounts missing (00-create-accounts.js) or wrong password`);
  }
  console.log(`pre-logged in ${PRELOGIN - failed}/${PRELOGIN}; late logins: ${USERS - PRELOGIN}`);
  return { tokens };
}

// ---------- 참여자 한 명의 행동 ----------
// VU 번호(1 … USERS) = 계정 번호. 1 … PRELOGIN 은 미리 로그인, 나머지는 LOGIN_WINDOW 안에서 로그인
let token = null;
let answered = false;
let answerAt = 0;   // 이 사람이 정답을 내는 시각 (테스트 시작 후 초)
let loginAt = 0;    // 늦게 로그인하는 사람의 로그인 시각
let initialized = false;

export default function (data) {
  const me = exec.vu.idInTest;
  const elapsed = (Date.now() - exec.scenario.startTime) / 1000;

  if (!initialized) {
    initialized = true;
    if (me <= PRELOGIN) {
      token = data.tokens[me - 1];
      answerAt = Math.random() * ANSWER_WINDOW;
    } else {
      loginAt = Math.random() * LOGIN_WINDOW;
    }
  }

  // 늦게 들어오는 10%: 자기 로그인 시각까지 기다렸다가 로그인
  if (!token) {
    if (elapsed < loginAt) { sleep(Math.min(loginAt - elapsed, 5)); return; }
    token = login(me);
    if (token) { loginOk.add(1); answerAt = elapsed + Math.random() * 10; } // 로그인하자마자 몇 초 안에 참여
    else { loginFail.add(1); think(); return; } // 실패하면 잠시 뒤 다시 시도 (사람처럼)
  }

  // 1) 퀴즈 상태 (인증 없음 — 화면이 주기적으로 부르는 것)
  get('status', `${BASE}/api/events/${EVENT_ID}/status`, null);

  // 2) 자기 차례면 정답 제출 1번
  if (!answered && elapsed >= answerAt) {
    answered = true;
    const wrong = Math.random() * 100 < WRONG_PCT;
    submitAnswer(token, wrong ? `wrong-${me}` : ANSWER);
  } else {
    // 3) 그 외에는 잔액 또는 거래 내역 (당첨됐는지 확인하는 행동)
    if (Math.random() < 0.5) get('balance', `${BASE}/api/points/balance`, token);
    else get('history', `${BASE}/api/points/history`, token);
  }

  think();
}

// ---------- 끝나고 1번: 이벤트 최종 상태 + 화면 요약 + 파일 저장 ----------
export function teardown() {
  const res = http.get(`${BASE}/api/events/${EVENT_ID}/status`, { timeout: '10s' });
  console.log(`event ${EVENT_ID} after test: ${res.status} ${res.body}`);
}

export function handleSummary(data) {
  const stamp = new Date().toISOString().slice(0, 19).replace(/:/g, '-');
  return {
    stdout: textSummary(data, { indent: ' ', enableColors: true }),
    [`results/03-event-day-prod-${stamp}.json`]: JSON.stringify(data, null, 2),
  };
}
