# ArgoCD UI · admin 로그인

| 항목 | 내용 |
|---|---|
| 주소 | ALB 에 노출하지 않는다 — 작업 서버에서 port-forward 로만 접속 (#206). `http://localhost:8080/argocd/` (접속 방법: `docs/04-infrastructure/terraform-guide.md` "관리 UI 접속") |
| 계정 | `admin` (공용). 비밀번호는 Secrets Manager `point-<env>/argocd` 의 bcrypt 해시로 고정 (#381) — 30-cluster 재생성·merge 후에도 같다 |
| 흐름 | Secrets Manager `point-<env>/argocd` → ExternalSecret `argocd-admin`(`admin-secret.yaml`, `creationPolicy: Merge`) → 차트가 만든 Secret `argocd-secret` 의 `admin.password`·`admin.passwordMtime` 만 덮어쓴다 |
| 반영 | ArgoCD 가 `argocd-secret` 을 감시해 바로 반영 (파드 재시작 없음). ExternalSecret 갱신 주기는 1h — 빨리 반영하려면 force-sync (§4.1 ②) |

Secrets Manager 에는 **평문 비밀번호를 넣지 않는다** — bcrypt 해시만 넣는다. 평문은 팀이 따로 공유한다 (레포·이슈·채팅에 쓰지 않는다).

## 비밀번호 설정·변경 (사람, AGENTS §4.1 ③ — 실행 전 계획, 실행 후 결과를 작업 이슈에 남긴다)

전제: `point-<env>/argocd` 칸(20-data)과 ESO 읽기 권한(30-cluster apply)이 있어야 한다 (#381).

```bash
# 1) bcrypt 해시 만들기 — 비밀번호는 프롬프트로 두 번 입력 (명령줄·셸 기록에 남지 않는다)
#    도구: Ubuntu/WSL `sudo apt install apache2-utils`, AL2023 `sudo dnf install httpd-tools`
HASH=$(htpasswd -nBC 10 "" | tr -d ':\n' | sed 's/^\$2y/$2a/')

# 2) Secrets Manager 에 넣기 (ENV = dev | prod). 키 이름에 점(.)을 쓰지 않는다 — ExternalSecret 이 JSON 경로로 해석한다
umask 077
jq -n --arg p "$HASH" --arg m "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{adminPassword: $p, adminPasswordMtime: $m}' > /tmp/argocd-admin.json
aws secretsmanager put-secret-value --secret-id point-$ENV/argocd --secret-string file:///tmp/argocd-admin.json
rm -f /tmp/argocd-admin.json; unset HASH
```

- `adminPasswordMtime` 이 바뀌면 기존 로그인 세션이 모두 끊긴다 (다시 로그인)
- 확인: ArgoCD UI 에서 Application `argocd-route` 의 ExternalSecret `argocd-admin` 이 Healthy(SecretSynced) → port-forward 로 `http://localhost:8080/argocd/` 에 새 비밀번호로 로그인
- 바꾼 뒤 1시간 안에 반영해야 하면 ExternalSecret force-sync (§4.1 ②, 사람)

## 참고

- 차트가 처음 만든 `argocd-initial-admin-secret` 은 이 설정 뒤에는 쓰이지 않는다 (남아 있어도 로그인은 `argocd-secret` 기준)
- GitHub SSO + RBAC (#206 후보 A) 를 도입하면 공용 `admin` 은 끄거나 비상용으로만 둔다
