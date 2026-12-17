// 04-event-timeline.js — 이벤트 하루를 시간 순서대로 재현 (event timeline scenario)
//
// 시간표 (13:20 에 실행 시작 기준. 실제 시각이 아니라 "실행 후 몇 초"로 동작한다):
//   13:20~13:25  (0~300s)    로그인 시작 — 일부(기본 15%)만 조금씩 로그인. 로그인한 사람은 대기 화면(퀴즈 상태)을 가끔 본다
//   13:25~13:30  (300~600s)  로그인 몰림 — 대부분(기본 80%) 로그인. KEDA 임시 cron 이 13:25 에 사전 확장 (#388)
//   13:30~       (600s~)     이벤트 시작 — 로그인은 거의 없음(기본 5% 가 처음 2분 안에). 전원 이벤트 참여:
//                            정답 제출 1번(처음 1분에 몰림) → 홈 화면이 2초마다 잔액·거래 내역·퀴즈 상태 3건 호출 (NFR-01 가정)
//
// NFR-01 가정 (docs/00-overview/requirements.md): 홈 화면 사용자 1명 = 2초마다 3건 = 1.5 RPS
//   → 목표 RPS 에 필요한 사용자 수 = TARGET_RPS ÷ 1.5
//   | TARGET_RPS | 사용자(계정) | 로그인 몰림 구간 초당 로그인 | 정답 제출 초당 (처음 1분) |
//   |  1,500     |  1,000       |  약 3/s                        |  약 17/s                   |  ← PC 한 대 한계 근처
//   |  5,000     |  3,334       |  약 9/s                        |  약 56/s                   |
//   |  7,000     |  4,667       |  약 12/s                       |  약 78/s                   |
//   | 10,000     |  6,667       |  약 18/s                       |  약 111/s                  |
//   | 15,000     | 10,000       |  약 27/s                       |  약 167/s                  |
//   | 20,000     | 13,334       |  약 36/s                       |  약 222/s                  |
//   5,000 이상은 PC 로는 못 만든다 → AWS 안 EC2 부하 발생기 (#375). 여러 대면 ACCOUNT_FROM 으로 계정 범위를 나눈다
//
// 테스트 길이가 15분(access token 수명)을 넘으므로 사람처럼 refresh 한다:
//   로그인 응답의 refresh token 쿠키(HttpOnly, path /api/auth)는 VU 마다 k6 쿠키 저장소에 남는다 → 13분이 지나거나 401 이면 POST /api/auth/refresh
//
// 전제 (사람이 먼저):
//   1) 계정 — 00-create-accounts.js 로 USERS 개 (예: 5,000 RPS → TO=3334)
//   2) 이 실행 전용 새 이벤트 — 런북 event-day.md D-1 관리자 API (eventId 매번 새로, 정답·재고)
//   3) 13:25 사전 확장 — KEDA 임시 cron (#388)
// 쓰기 주의: 당첨(202) → prod 원장(point_ledger)에 테스트 계정 적립 (append-only)
//
// 실행 (load-test/k6 에서, 13:20 에):
//   read -s -p "Test account password: " LT_PW && export LT_PW && echo
//   export BASE_URL=https://<prod 도메인>
//   read -s -p "Quiz answer: " QUIZ_ANSWER && export QUIZ_ANSWER && echo
//   EVENT_ID=evt-lt-1210-1330 TARGET_RPS=1500 k6 run --summary-export results/04-event-timeline-<이름>.json 04-event-timeline.js
// 요약 화면은 k6 기본 요약을 쓴다. 결과 파일은 --summary-export 로 남긴다
//   (외부 jslib.k6.io import 를 쓰지 않는다 — prod VPC DNS Firewall 이 허용 목록 밖 도메인을 막는다, #255·#372)
// 설정 (환경 변수):
//   BASE_URL      대상 주소 (필수, 예: https://<prod 도메인>)
//   LT_PW · EVENT_ID · QUIZ_ANSWER  필수
//   TARGET_RPS     이벤트 구간 목표 RPS (기본 1500). USERS 를 주면 USERS 가 우선
//   USERS          사용자 수 = 계정 수 (기본 TARGET_RPS ÷ 1.5)
//   ACCOUNT_FROM   첫 계정 번호 (기본 1). 부하 발생기 2대면 1대는 1, 다른 1대는 USERS+1
//   TRICKLE_PCT · PEAK_PCT · LATE_PCT   로그인 시점 비율 % (기본 15 · 80 · 5)
//   TRICKLE_SECONDS · PEAK_SECONDS      구간 길이 (기본 300 · 300)
//   EVENT_SECONDS  이벤트 구간 길이 (기본 600 = 10분)
//   ANSWER_WINDOW  정답 제출이 몰리는 구간 초 (기본 60)
//   WRONG_PCT      오답 비율 % (기본 10)
//   HOME_INTERVAL  홈 화면 갱신 주기 초 (기본 2, ±20%)
//   WAIT_INTERVAL  이벤트 전 대기 화면이 퀴즈 상태를 보는 주기 초 (기본 10)
//   ABORT_FAIL_PCT 실패율이 이 % 를 넘으면 자동 중단 (기본 5). 0 = 중단 안 함 — 부하 중 DR 전환 테스트용
//   MINUTE_STATS   1 이면 분 단위 실패율·응답 시간을 요약에 남기고, 1번 VU 가 끊김·회복 시각을 로그로 찍는다 (기본 0)
//
// 부하 중 DR 전환 (README "부하 중 DR 전환"): 이벤트 API 의 503 EVENT_MAINTENANCE 는 DR 의 정상 응답(ADR-0004)이라
//   실패에 넣지 않고 event_maintenance 로 따로 센다

import http from 'k6/http';
import exec from 'k6/execution';
import { check, sleep } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';

// ---------- 설정 ----------
const BASE = __ENV.BASE_URL; // 예: https://<prod 도메인> — 레포가 public 이라 도메인을 코드에 쓰지 않는다
if (!BASE) throw new Error('Set BASE_URL (e.g. https://<prod domain>)');

const PASSWORD = __ENV.LT_PW;
const EVENT_ID = __ENV.EVENT_ID;
const ANSWER = __ENV.QUIZ_ANSWER;
if (!PASSWORD) throw new Error('Set LT_PW to the test account password');
if (!EVENT_ID) throw new Error('Set EVENT_ID to a NEW event created for this run (runbook event-day.md D-1)');
if (!ANSWER) throw new Error('Set QUIZ_ANSWER to that event\'s answer');

const TARGET_RPS = Number(__ENV.TARGET_RPS || 1500);
const USERS = Number(__ENV.USERS || Math.ceil(TARGET_RPS / 1.5));
const ACCOUNT_FROM = Number(__ENV.ACCOUNT_FROM || 1);
const TRICKLE_PCT = Number(__ENV.TRICKLE_PCT || 15);
const PEAK_PCT = Number(__ENV.PEAK_PCT || 80);
const TRICKLE_SECONDS = Number(__ENV.TRICKLE_SECONDS || 300);
const PEAK_SECONDS = Number(__ENV.PEAK_SECONDS || 300);
const EVENT_SECONDS = Number(__ENV.EVENT_SECONDS || 600);
const ANSWER_WINDOW = Number(__ENV.ANSWER_WINDOW || 60);
const WRONG_PCT = Number(__ENV.WRONG_PCT || 10);
const HOME_INTERVAL = Number(__ENV.HOME_INTERVAL || 2);
const WAIT_INTERVAL = Number(__ENV.WAIT_INTERVAL || 10);
const ABORT_FAIL_PCT = Number(__ENV.ABORT_FAIL_PCT || 5);
if (!(ABORT_FAIL_PCT >= 0 && ABORT_FAIL_PCT <= 100)) throw new Error('ABORT_FAIL_PCT must be 0..100 (0 = never abort)');
const MINUTE_STATS = __ENV.MINUTE_STATS === '1';
const LATE_LOGIN_SECONDS = 120; // 이벤트 시작 후 늦은 로그인이 들어오는 구간
const REFRESH_AFTER = 13 * 60; // access token 수명 15분 → 13분 지나면 미리 갱신

const EVENT_START = TRICKLE_SECONDS + PEAK_SECONDS; // 실행 후 이 초에 이벤트 시작 (기본 600s = 13:30)
const TOTAL_SECONDS = EVENT_START + EVENT_SECONDS;

const JSON_HEADERS = { 'Content-Type': 'application/json' };

// 정답 제출의 409 · 410 · 422 는 정상 업무 응답 → http_req_failed 에 넣지 않는다
http.setResponseCallback(http.expectedStatuses({ min: 200, max: 299 }, 409, 410, 422));

// ---------- 집계 ----------
// 태그 api: login · refresh · status · answer · balance · history / phase: trickle · peak · event
const apiTime = new Trend('api_time', true);
const apiFailed = new Rate('api_failed');   // 무응답 · 5xx · (answer 외) 200 아닌 응답 — 자동 중단 기준
const noAnswer = new Counter('no_answer');
const server5xx = new Counter('server_5xx');
const loginOk = new Counter('login_ok');
const loginFail = new Counter('login_failed');
const refreshOk = new Counter('refresh_ok');
const refreshFail = new Counter('refresh_failed');
const answerWin = new Counter('answer_202_win');
const answerLose = new Counter('answer_200_sold_out');
const answerWrong = new Counter('answer_422_wrong');
const answerDup = new Counter('answer_409_duplicate');
const answerClosed = new Counter('answer_410_closed');
const answerOther = new Counter('answer_other');
const eventMaintenance = new Counter('event_maintenance'); // DR 중 이벤트 API 503 EVENT_MAINTENANCE (ADR-0004)

const thresholds = {
  // 처음 2분은 기다렸다가 실패가 ABORT_FAIL_PCT(기본 5%) 를 넘으면 중단 (prod 보호). 0 이면 기록만
  api_failed: [ABORT_FAIL_PCT > 0
    ? { threshold: `rate<${ABORT_FAIL_PCT / 100}`, abortOnFail: true, delayAbortEval: '120s' }
    : 'rate>=0'],
};
if (MINUTE_STATS) {
  for (let m = 0; m <= Math.floor(TOTAL_SECONDS / 60); m++) { // 마지막 칸은 gracefulStop 구간
    thresholds[`api_failed{minute:${minuteTag(m)}}`] = ['rate>=0'];
    thresholds[`api_time{minute:${minuteTag(m)}}`] = ['p(95)>=0'];
  }
}
for (const phase of ['trickle', 'peak', 'event']) {
  for (const api of ['login', 'refresh', 'status', 'answer', 'balance', 'history']) {
    thresholds[`api_time{phase:${phase},api:${api}}`] = ['p(95)>=0']; // 기록만 — 구간·API 별 p95 를 요약에 보이기 위해
  }
  thresholds[`api_failed{phase:${phase}}`] = ['rate>=0'];
}

export const options = {
  setupTimeout: '2m',
  // k6 는 기본으로 iteration 이 끝날 때마다 VU 의 cookie 를 지운다. 이 script 는 iteration 1번 = 화면 갱신 1번(약 2초)이라
  // login 때 받은 refresh cookie(point_refresh) 가 바로 사라져 refresh 가 모두 401 이 됐다 (2026-12-10·11 실행, #372).
  // 브라우저처럼 cookie 를 유지한다
  noCookiesReset: true,
  summaryTrendStats: ['avg', 'med', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    event_timeline: {
      executor: 'constant-vus', // VU 하나 = 사용자 한 명 (계정 하나)
      vus: USERS,
      duration: `${TOTAL_SECONDS}s`,
      gracefulStop: '15s',
    },
  },
  thresholds,
};

// ---------- 도우미 ----------
function email(i) {
  return `loadtest-${String(i).padStart(3, '0')}@example.com`;
}

function minuteTag(m) {
  return String(m).padStart(3, '0');
}

function phaseAt(t) {
  if (t < TRICKLE_SECONDS) return 'trickle';
  if (t < EVENT_START) return 'peak';
  return 'event';
}

function elapsed() {
  return (Date.now() - exec.scenario.startTime) / 1000;
}

function jitter(seconds, pct) {
  return seconds * (1 - pct + Math.random() * 2 * pct);
}

function record(api, res, failed) {
  const t = elapsed();
  const tags = { api, phase: phaseAt(t) };
  if (MINUTE_STATS) {
    tags.minute = minuteTag(Math.floor(t / 60)); // 응답이 끝난 시각 기준
    if (exec.vu.idInTest === 1 && failed !== down) {
      down = failed;
      console.log(`${failed ? 'DOWN' : 'UP'} +${Math.round(t)}s ${new Date().toISOString()} api=${api} status=${res.status}`);
    }
  }
  apiTime.add(res.timings.duration, tags);
  apiFailed.add(failed, tags);
  if (res.status === 0) noAnswer.add(1, tags);
  else if (res.status >= 500) server5xx.add(1, tags);
}

// ---------- 사용자 한 명의 상태 (VU 마다 따로) ----------
let me = 0;              // 계정 번호
let loginAt = 0;         // 로그인할 시각 (실행 후 초)
let answerAt = 0;        // 정답 낼 시각
let token = null;
let tokenAt = 0;         // access token 받은 시각
let answered = false;
let ready = false;
let down = false;        // 마지막 요청이 실패했는가 (MINUTE_STATS 로그용)

function init() {
  ready = true;
  me = ACCOUNT_FROM + exec.vu.idInTest - 1;
  const roll = Math.random() * 100;
  if (roll < TRICKLE_PCT) loginAt = Math.random() * TRICKLE_SECONDS;
  else if (roll < TRICKLE_PCT + PEAK_PCT) loginAt = TRICKLE_SECONDS + Math.random() * PEAK_SECONDS;
  else loginAt = EVENT_START + Math.random() * LATE_LOGIN_SECONDS;
  answerAt = EVENT_START + Math.random() * ANSWER_WINDOW;
}

function login() {
  const res = http.post(`${BASE}/api/auth/login`, JSON.stringify({ email: email(me), password: PASSWORD }),
    { headers: JSON_HEADERS, timeout: '10s', tags: { api: 'login', phase: phaseAt(elapsed()) } });
  record('login', res, res.status !== 200);
  check(res, { 'login succeeded': (r) => r.status === 200 });
  if (res.status === 200) {
    token = res.json('data.accessToken');
    tokenAt = elapsed();
    loginOk.add(1);
  } else {
    loginFail.add(1);
  }
}

function refresh() {
  // refresh token 은 쿠키 — k6 가 VU 쿠키 저장소에서 자동으로 보낸다
  const res = http.post(`${BASE}/api/auth/refresh`, null,
    { timeout: '10s', tags: { api: 'refresh', phase: phaseAt(elapsed()) } });
  record('refresh', res, res.status !== 200);
  if (res.status === 200) {
    token = res.json('data.accessToken');
    tokenAt = elapsed();
    refreshOk.add(1);
  } else {
    refreshFail.add(1);
    token = null; // 다시 로그인
  }
}

function authGet(api, path) {
  const res = http.get(`${BASE}${path}`,
    { headers: { Authorization: `Bearer ${token}` }, timeout: '10s', tags: { api, phase: phaseAt(elapsed()) } });
  if (res.status === 401) { refresh(); return; } // 만료 — 갱신 후 다음 주기에
  record(api, res, res.status !== 200);
}

/** DR 의 이벤트 점검 응답인가. AWS 앱·로드밸런서의 다른 503 은 실패로 둔다 */
function isMaintenance(res) {
  return res.status === 503 && String(res.body).includes('EVENT_MAINTENANCE');
}

function status() {
  const res = http.get(`${BASE}/api/events/${EVENT_ID}/status`,
    { timeout: '10s', tags: { api: 'status', phase: phaseAt(elapsed()) } });
  if (isMaintenance(res)) {
    eventMaintenance.add(1, { api: 'status' });
    record('status', res, false);
    return;
  }
  record('status', res, res.status !== 200);
}

function submitAnswer() {
  answered = true;
  const answer = Math.random() * 100 < WRONG_PCT ? `wrong-${me}` : ANSWER;
  const res = http.post(`${BASE}/api/events/${EVENT_ID}/answers`, JSON.stringify({ answer }),
    { headers: Object.assign({ Authorization: `Bearer ${token}` }, JSON_HEADERS), timeout: '10s',
      tags: { api: 'answer', phase: phaseAt(elapsed()) } });
  if (isMaintenance(res)) {
    eventMaintenance.add(1, { api: 'answer' });
    record('answer', res, false);
    return;
  }
  record('answer', res, res.status === 0 || res.status >= 500);
  if (res.status === 202) answerWin.add(1);
  else if (res.status === 200) answerLose.add(1);
  else if (res.status === 422) answerWrong.add(1);
  else if (res.status === 409) answerDup.add(1);
  else if (res.status === 410) answerClosed.add(1);
  else if (res.status === 401) { answered = false; refresh(); } // 만료 — 갱신 후 다시
  else answerOther.add(1);
}

// ---------- 시작 전 1번 ----------
export function setup() {
  const res = http.get(`${BASE}/api/events/${EVENT_ID}/status`, { timeout: '10s' });
  if (res.status !== 200) throw new Error(`event ${EVENT_ID} status -> ${res.status} ${res.body}`);
  console.log(`users=${USERS} (accounts ${ACCOUNT_FROM}..${ACCOUNT_FROM + USERS - 1}), event starts at +${EVENT_START}s, total ${TOTAL_SECONDS}s`);
  console.log(`event ${EVENT_ID}: ${res.body}`);
}

// ---------- 사용자 한 명의 행동 (반복) ----------
export default function () {
  if (!ready) init();
  const t = elapsed();

  // 1) 아직 로그인 전: 자기 로그인 시각까지 기다린다
  if (!token) {
    if (t < loginAt) { sleep(Math.min(loginAt - t, 5)); return; }
    login();
    if (!token) sleep(jitter(4, 0.5)); // 실패하면 사람처럼 잠시 뒤 다시
    return;
  }

  // 2) access token 이 오래됐으면 미리 갱신
  if (t - tokenAt > REFRESH_AFTER) refresh();
  if (!token) return;

  // 3) 이벤트 시작 전: 대기 화면 — 퀴즈 상태만 가끔
  if (t < EVENT_START) {
    status();
    sleep(jitter(WAIT_INTERVAL, 0.2));
    return;
  }

  // 4) 이벤트: 자기 차례면 정답 제출 1번 (늦게 로그인한 사람은 로그인 직후)
  if (!answered && t >= answerAt) submitAnswer();

  // 5) 홈 화면: 2초마다 잔액 · 거래 내역 · 퀴즈 상태 (NFR-01)
  authGet('balance', '/api/points/balance');
  authGet('history', '/api/points/history');
  status();
  sleep(jitter(HOME_INTERVAL, 0.2));
}

export function teardown() {
  const res = http.get(`${BASE}/api/events/${EVENT_ID}/status`, { timeout: '10s' });
  console.log(`event ${EVENT_ID} after test: ${res.status} ${res.body}`);
}
