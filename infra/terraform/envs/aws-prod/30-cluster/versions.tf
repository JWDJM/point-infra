# envs/aws-prod/30-cluster: EKS, 노드 → DB/Redis 규칙, Pod Identity(LBC·ESO·Karpenter), sg-alb
# 클러스터 안은 ArgoCD 설치 + root Application 까지만. 컨트롤러·NodePool·앱은 ArgoCD 가 Git 에서 채운다 (ADR-0009)
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws  = { source = "hashicorp/aws", version = "~> 6.0" }
    helm = { source = "hashicorp/helm", version = "~> 3.0" }
  }
  # bucket 은 bootstrap/aws 가 만든 이름 (init 때 -backend-config="bucket=..." 으로 덮어쓸 수 있다)
  # key 에 환경 이름이 들어간다 → dev 와 prod 의 state 가 섞이지 않는다 (ADR-0023)
  backend "s3" {
    bucket       = "point-platform-tfstate-CHANGE_ME"
    key          = "aws/prod/cluster/terraform.tfstate"
    region       = "ap-northeast-2"
    encrypt      = true
    use_lockfile = true # S3 네이티브 락 (DynamoDB 불필요)
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = local.tags }
}

# 이 계층이 만든 EKS 에 ArgoCD 를 설치한다. 토큰은 plan·apply 때마다 새로 받는다 (15분 유효)
data "aws_eks_cluster_auth" "this" {
  name = module.eks.cluster_name
}

provider "helm" {
  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
    token                  = data.aws_eks_cluster_auth.this.token
  }
}
