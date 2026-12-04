# modules/aws/argocd-bootstrap

EKS 에 ArgoCD(Helm `argo-cd`)를 설치하고 Application 2개를 만든다 (ADR-0009).

| Application | 보는 경로 | 역할 |
|---|---|---|
| `root-aws-<env>` | `k8s/argocd/aws-<env>/` | App of Apps — Karpenter → NodePool·LBC·ESO·KEDA 순서(sync-wave)로 채운다 |
| `apps-aws-<env>` | `k8s/overlays/aws-<env>-ecr/` (overlay 래퍼) | 앱(서비스 4개 + web + db-migration). 이미지 주소를 `kustomize.images` 로 덮어쓴다 (#100) |

- ArgoCD 파드는 system 노드그룹에 뜬다 (`nodeSelector workload=system` + `CriticalAddonsOnly` toleration). 설치 시점에는 Karpenter 노드가 아직 없기 때문이다 (ADR-0022).
- **UI 주소 `https://<도메인>/argocd/`** (#206): `configs.params` 에 `server.insecure=true`(ALB 가 TLS 종료, 파드는 HTTP), `server.rootpath`·`server.basehref=/argocd`. 경로 규칙(HTTPRoute·TargetGroupConfiguration)은 `k8s/platform/argocd` (Application `argocd-route`). 접근은 sg-alb 허용 CIDR(`alb_https_ingress_cidrs`)만.
  - port-forward 로 볼 때: `kubectl -n argocd port-forward svc/argocd-server 8080:80` → `http://localhost:8080/argocd/`
  - CLI: `argocd login <도메인> --grpc-web --grpc-web-root-path /argocd`
- **앱 Application 을 Git 이 아니라 여기서 만드는 이유**: overlay 의 이미지 주소는 `ACCOUNT_ID` 자리표시자다. Public 레포라 계정 ID 를 커밋할 수 없으므로, 호출하는 쪽(30-cluster)이 `aws_caller_identity` 로 만든 `image_registry` 를 Application 에 넣는다. 태그(`newTag`)는 Git 값(CI 봇 커밋)을 그대로 쓴다.
- **래퍼(`aws-<env>-ecr`)를 보는 이유**: ArgoCD 는 `kustomize edit set image <이름>=<주소>` 를 path 의 kustomization 에 실행한다. overlay 에 직접 실행하면 같은 이름 항목이 바뀌면서 `newTag` 가 지워진다(첫 적용에서 event-service `0.1.0` → `latest` 로 확인). 래퍼는 overlay 를 `resources` 로만 감싸고, Application 은 overlay 가 만든 `ACCOUNT_ID.dkr.ecr.../<서비스>` 를 실제 주소로 바꾼다 → 안쪽에서 붙은 태그가 유지된다.
- 앱 Application 은 root 의 sync-wave 밖에 있다. 새 클러스터에서는 플랫폼(Karpenter·ESO)보다 먼저 sync 를 시작할 수 있으며, db-migration Sync hook 이 실패하면 `retry`(최대 10회, 최대 5분 간격)로 플랫폼이 준비될 때까지 다시 시도한다.
- Application 설정(경로·이미지 목록·syncPolicy)을 바꾸려면 Git 머지가 아니라 30-cluster `terraform apply` 가 필요하다. 이미지를 추가하면 `app_images` 와 overlay `images` 를 함께 고친다.
- 입력·출력: `variables.tf`, `outputs.tf`. helm provider 는 `envs/aws-<env>/30-cluster` 에서 선언한다 (EKS 와 같은 root).
