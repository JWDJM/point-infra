# modules/aws/argocd-bootstrap

EKS 에 ArgoCD(Helm `argo-cd`)를 설치하고 root Application `root-aws-<env>` 1개만 만든다 (ADR-0009). root Application 은 `k8s/argocd/aws-<env>/` 를 보고, 그 안의 Application 들이 Karpenter → NodePool·LBC·ESO·KEDA → 앱 순서(sync-wave)로 채운다.

- ArgoCD 파드는 system 노드그룹에 뜬다 (`nodeSelector workload=system` + `CriticalAddonsOnly` toleration). 설치 시점에는 Karpenter 노드가 아직 없기 때문이다 (ADR-0022).
- 입력·출력: `variables.tf`, `outputs.tf`. helm provider 는 `envs/aws-<env>/30-cluster` 에서 선언한다 (EKS 와 같은 root).
