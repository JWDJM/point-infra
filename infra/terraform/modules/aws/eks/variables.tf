variable "name" {
  description = "리소스 이름 접두사 (point-<env>)"
  type        = string
}

variable "cluster_name" {
  description = "EKS 클러스터 이름 (point-<env>-eks)"
  type        = string
}

variable "cluster_version" {
  description = "Kubernetes 버전 (Karpenter 1.15.x 호환 — 개인 샌드박스 #8·#11 에서 1.37 검증)"
  type        = string
  default     = "1.37"
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "subnet_ids" {
  description = "Private-App 서브넷 ID"
  type        = list(string)
}

variable "api_allowed_cidrs" {
  description = "EKS API public 엔드포인트 허용 CIDR (팀원 공인 IP /32). 0.0.0.0/0 금지"
  type        = list(string)

  validation {
    condition     = length(var.api_allowed_cidrs) > 0 && !contains(var.api_allowed_cidrs, "0.0.0.0/0")
    error_message = "api_allowed_cidrs 는 1개 이상, 0.0.0.0/0 은 넣지 않는다."
  }
}

variable "alb_ingress_cidrs" {
  description = "Gateway ALB(sg-alb) HTTP 허용 CIDR (network-design §4). 0.0.0.0/0 금지 (도메인·ACM 후 443 만 예외)"
  type        = list(string)

  validation {
    condition     = length(var.alb_ingress_cidrs) > 0 && !contains(var.alb_ingress_cidrs, "0.0.0.0/0")
    error_message = "alb_ingress_cidrs 는 1개 이상, 0.0.0.0/0 은 넣지 않는다."
  }
}

variable "alb_https_ingress_cidrs" {
  description = "Gateway ALB(sg-alb) HTTPS(443) 허용 CIDR. null 이면 alb_ingress_cidrs 와 같다. 0.0.0.0/0 은 443 에만 허용 (공통 규칙 §4 예외, 출시 때 prod)"
  type        = list(string)
  default     = null

  validation {
    condition     = try(length(var.alb_https_ingress_cidrs) > 0, true)
    error_message = "alb_https_ingress_cidrs 는 null(= alb_ingress_cidrs) 이거나 1개 이상."
  }
}

variable "alb_http_healthcheck_cidrs" {
  description = "Gateway ALB(sg-alb) HTTP(80) 를 추가로 허용할 Route 53 헬스체크 확인 지점 CIDR — ADR-0030, #508. 비우면 규칙 없음. 헬스체크의 regions 와 같은 리전 대역만 넣는다 (관리형 prefix list 는 SG 규칙 한도를 최대 크기만큼 차지해 60 을 넘는다)"
  type        = list(string)
  default     = []

  validation {
    condition     = !contains(var.alb_http_healthcheck_cidrs, "0.0.0.0/0")
    error_message = "alb_http_healthcheck_cidrs 에 0.0.0.0/0 은 넣지 않는다."
  }
}

variable "admin_principal_arns" {
  description = "클러스터 관리자 Access Entry 를 줄 IAM 사용자/역할 ARN (apply 주체는 자동 등록 — 넣으면 중복 충돌)"
  type        = list(string)
  default     = []
}

variable "system_instance_types" {
  description = "system 노드그룹 인스턴스 타입 (컨트롤러 전용, ADR-0022)"
  type        = list(string)
  default     = ["t3.medium"]
}

variable "system_min_size" {
  description = "system 노드 최소 수 (한 대가 죽어도 컨트롤러가 남도록 2 이상)"
  type        = number
  default     = 2
}

variable "system_max_size" {
  description = "system 노드 최대 수"
  type        = number
  default     = 3
}

variable "system_desired_size" {
  description = "system 노드 처음 수 (모듈이 이후 변경을 무시)"
  type        = number
  default     = 2
}

variable "log_retention_days" {
  description = "컨트롤 플레인 로그 보관 일수"
  type        = number
  default     = 30
}

variable "eso_secret_arns" {
  description = "External Secrets 가 읽을 Secrets Manager ARN (앱 비밀 칸 + 필요 시 RDS 마스터 비밀)"
  type        = list(string)
}

variable "tags" {
  description = "공통 태그 (project, env, managed-by, cost-center)"
  type        = map(string)
  default     = {}
}

variable "addon_versions" {
  description = "EKS 애드온 버전 고정 (#231) — 올릴 때는 PR 로 바꾸고 dev 먼저 적용. 빈 값이면 모듈이 최신 빌드를 고른다"
  type        = map(string)
  default = {
    "vpc-cni"                = "v1.23.3-eksbuild.3"
    "coredns"                = "v1.14.7-eksbuild.42"
    "kube-proxy"             = "v1.37.0-eksbuild.45"
    "eks-pod-identity-agent" = "v1.5.0-eksbuild.3"
    "metrics-server"         = "v0.9.1-eksbuild.2"
    "aws-ebs-csi-driver"     = "v1.69.0-eksbuild.1" # #269
  }
}
