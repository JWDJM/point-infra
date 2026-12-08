# 모니터링 파드 권한 (Pod Identity — modules/aws/eks/pod-identity.tf 의 LBC·ESO 와 같은 방식)
#   1) monitoring/loki    → Loki 버킷 읽기·쓰기 (이 버킷만)
#   2) monitoring/grafana → CloudWatch 지표·로그 읽기 (RDS, ElastiCache, ALB 를 Grafana 에서 조회)
# 서비스계정 이름이 values 파일과 다르면 파드는 뜨지만 AWS 호출이 AccessDenied 로 실패한다
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# --- Loki ---
data "aws_iam_policy_document" "loki" {
  statement {
    sid       = "ListBucket"
    actions   = ["s3:ListBucket"]
    resources = [var.loki_bucket_arn]
  }
  statement {
    sid       = "ReadWriteObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.loki_bucket_arn}/*"]
  }
}

resource "aws_iam_policy" "loki" {
  name   = "${var.name}-loki"
  policy = data.aws_iam_policy_document.loki.json
  tags   = var.tags
}

resource "aws_iam_role" "loki" {
  name               = "${var.name}-loki"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "loki" {
  role       = aws_iam_role.loki.name
  policy_arn = aws_iam_policy.loki.arn
}

resource "aws_eks_pod_identity_association" "loki" {
  cluster_name    = var.cluster_name
  namespace       = var.namespace
  service_account = var.loki_service_account
  role_arn        = aws_iam_role.loki.arn
  tags            = var.tags
}

# --- Grafana (CloudWatch 읽기 전용) ---
# Grafana CloudWatch 데이터소스 문서의 권장 정책 중 읽기만 (지표 조회 + Logs Insights 조회 + 리소스 이름 조회)
data "aws_iam_policy_document" "grafana_cloudwatch" {
  #checkov:skip=CKV_AWS_356:CloudWatch 지표·로그 조회 API 는 리소스 단위 권한을 지원하지 않는다 (읽기 액션만)
  statement {
    sid = "ReadMetrics"
    actions = [
      "cloudwatch:DescribeAlarmsForMetric",
      "cloudwatch:DescribeAlarmHistory",
      "cloudwatch:DescribeAlarms",
      "cloudwatch:ListMetrics",
      "cloudwatch:GetMetricData",
      "cloudwatch:GetInsightRuleReport",
    ]
    resources = ["*"] # CloudWatch 지표 API 는 리소스 단위 권한을 지원하지 않는다
  }
  statement {
    sid = "ReadLogs"
    actions = [
      "logs:DescribeLogGroups",
      "logs:GetLogGroupFields",
      "logs:StartQuery",
      "logs:StopQuery",
      "logs:GetQueryResults",
      "logs:GetLogEvents",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "ReadResourceNames"
    actions   = ["ec2:DescribeTags", "ec2:DescribeInstances", "ec2:DescribeRegions", "tag:GetResources"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "grafana_cloudwatch" {
  name   = "${var.name}-grafana-cloudwatch"
  policy = data.aws_iam_policy_document.grafana_cloudwatch.json
  tags   = var.tags
}

resource "aws_iam_role" "grafana" {
  name               = "${var.name}-grafana"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "grafana_cloudwatch" {
  role       = aws_iam_role.grafana.name
  policy_arn = aws_iam_policy.grafana_cloudwatch.arn
}

resource "aws_eks_pod_identity_association" "grafana" {
  cluster_name    = var.cluster_name
  namespace       = var.namespace
  service_account = var.grafana_service_account
  role_arn        = aws_iam_role.grafana.arn
  tags            = var.tags
}
