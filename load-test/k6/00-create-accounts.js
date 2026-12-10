// 00-create-accounts.js — 테스트 계정을 한 번에 만든다 (one-time account setup)
//
// 03-event-day.js 는 참여자 수만큼 계정이 필요하다 (기본 1000명 — loadtest-001 ~ loadtest-1000).
// 가입도 bcrypt 를 쓰므로 천천히(기본 초당 10건) 만든다. 이미 있는 계정은 409 → 그대로 통과.
//
// 실행 (load-test/k6 에서):
//   read -s -p "Test account password: " LT_PW && export LT_PW && echo
//   export BASE_URL=https://<prod 도메인>
//   FROM=51 TO=1000 k6 run 00-create-accounts.js
// 설정 (환경 변수):
//   BASE_URL      대상 주소 (필수, 예: https://<prod 도메인>)
//   LT_PW   테스트 계정 비밀번호 (필수, 파일에 적지 않는다 — 기존 계정과 같은 비밀번호)
//   FROM    첫 계정 번호 (기본 1)
//   TO      마지막 계정 번호 (기본 1000)
//   RATE    초당 가입 수 (기본 10)

import http from 'k6/http';
import exec from 'k6/execution';
import { Counter } from 'k6/metrics';

// prod 전용
const BASE = __ENV.BASE_URL; // 예: https://<prod 도메인> — 레포가 public 이라 도메인을 코드에 쓰지 않는다
if (!BASE) throw new Error('Set BASE_URL (e.g. https://<prod domain>)');

const PASSWORD = __ENV.LT_PW;
if (!PASSWORD) throw new Error('Set LT_PW to the test account password');

const FROM = Number(__ENV.FROM || 1);
const TO = Number(__ENV.TO || 1000);
const RATE = Number(__ENV.RATE || 10);
const COUNT = TO - FROM + 1;
if (COUNT < 1) throw new Error('TO must be >= FROM');

const created = new Counter('accounts_created');
const existed = new Counter('accounts_already_existed');
const failed = new Counter('accounts_failed');

export const options = {
  scenarios: {
    create: {
      executor: 'constant-arrival-rate', // 초당 RATE 건
      rate: RATE,
      timeUnit: '1s',
      duration: `${Math.ceil(COUNT / RATE)}s`,
      preAllocatedVUs: RATE * 2,
      maxVUs: RATE * 5,
    },
  },
  thresholds: { accounts_failed: ['count==0'] },
};

// 03-event-day.js 와 같은 규칙 — 번호 3자리 이상 (001 … 999, 1000 …)
function email(i) {
  return `loadtest-${String(i).padStart(3, '0')}@example.com`;
}

export default function () {
  const i = FROM + exec.scenario.iterationInTest;
  if (i > TO) return; // 마지막 초에 남는 iteration
  const res = http.post(
    `${BASE}/api/auth/signup`,
    JSON.stringify({ email: email(i), password: PASSWORD, name: `loadtest ${i}` }),
    { headers: { 'Content-Type': 'application/json' }, timeout: '10s' }
  );
  if (res.status === 201) created.add(1);
  else if (res.status === 409) existed.add(1);
  else {
    failed.add(1);
    console.error(`signup ${email(i)} -> ${res.status} ${res.body}`);
  }
}
