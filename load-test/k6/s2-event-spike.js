// S2 Spike: 0 → 5,000 RPS (10초) → 5분 유지
// 실행: k6 run -e BASE_URL=https://api.example.com -e EVENT_ID=evt-test -e QUIZ_ANSWER='Pilot Light' load-test/k6/s2-event-spike.js
// 응답 코드 (event-service QuizController): 202 당첨 / 200 낙첨 / 422 오답 / 409 중복 / 410 마감 → 모두 정상 응답
import http from 'k6/http';
import { check } from 'k6';

// k6 기본값은 2xx~3xx 만 성공 → 409(중복)·410(마감)·422(오답)가 http_req_failed 로 집계돼 임계값이 깨지지 않게 한다
http.setResponseCallback(http.expectedStatuses({ min: 200, max: 299 }, 409, 410, 422));

export const options = {
  scenarios: {
    spike: {
      executor: 'ramping-arrival-rate',
      startRate: 0,
      timeUnit: '1s',
      preAllocatedVUs: 2000,
      maxVUs: 10000,
      stages: [
        { target: 5000, duration: '10s' },
        { target: 5000, duration: '5m' },
        { target: 0, duration: '30s' },
      ],
    },
  },
  thresholds: {
    http_req_duration: ['p(95)<500'],
    http_req_failed: ['rate<0.001'],
  },
};

const BASE = __ENV.BASE_URL || 'http://localhost:8081';
const EVENT = __ENV.EVENT_ID || 'evt-local';
// 이벤트 생성 때 넣은 정답 (point-backend#56). 기본값은 local 데모 이벤트 evt-local 의 정답.
// 오답이면 422 로 재고 차감 경로(Lua DECR·XADD)를 타지 않으므로, 피크 부하를 재현하려면 정답을 넣는다
const ANSWER = __ENV.QUIZ_ANSWER || 'Pilot Light';

export default function () {
  const userId = 1 + Math.floor(Math.random() * 1_000_000); // 1 이상 (event-service 는 userId <= 0 을 400 처리)
  // TODO: 사전 발급 JWT 풀에서 토큰 선택
  const res = http.post(`${BASE}/api/events/${EVENT}/answers`,
    JSON.stringify({ answer: ANSWER }),
    { headers: { 'Content-Type': 'application/json', 'X-User-Id': String(userId) } });
  check(res, { 'accepted|ok|wrong|dup|closed': (r) => [200, 202, 422, 409, 410].includes(r.status) });
}
