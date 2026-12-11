# 계정 감사 trail — AWS API 변경 이력을 로그 아카이브 S3 에 장기 보관한다 (goal #457, #460)
# 계정 단위 리소스지만 prod 로그 아카이브 버킷과 같은 root 에 둔다 — 버킷 정책(cloudtrail_trail_name)이 먼저 적용되게 depends_on 으로 묶는다
#
# 이 계정에는 조직 trail(bespin-sec-evidence)이 이미 있다 — 로그가 조직 관리 계정 버킷으로 가서 우리가 읽을 수 없다.
# 관리 이벤트는 계정의 첫 사본만 무료라 이 trail 은 과금된다 → **쓰기(변경) 이벤트만** 남긴다 (읽기·조회 이벤트 제외, #460 결정 ①)
#   감사에 필요한 건 "누가 무엇을 만들고·바꾸고·지웠나" 다. Describe·List·Get 은 양이 많고 감사 가치가 작다
# 공용 계정이라 다른 팀의 변경 이벤트도 함께 남는다 (#460 결정 A: 계정 전체)
resource "aws_cloudtrail" "audit" {
  #checkov:skip=CKV_AWS_35:SSE-S3 로 암호화한다 — 팀 규칙(.checkov.yaml CKV_AWS_145), KMS 키 관리 부담 대비 이득이 작다
  #checkov:skip=CKV_AWS_252:SNS 알림 불필요 — 로그 파일 도착 알림을 쓰지 않는다
  #checkov:skip=CKV2_AWS_10:CloudWatch Logs 사본 불필요 — 과금이 늘고, 조회는 S3 + Athena 로 한다 (#465)
  name           = "point-audit" # 20-data main.tf 의 cloudtrail_trail_name 과 같아야 한다
  s3_bucket_name = module.log_archive.bucket_name

  is_multi_region_trail         = true # 다른 리전에서 만든 리소스도 남긴다
  include_global_service_events = true # IAM·STS 같은 글로벌 서비스 (us-east-1 에서 발생)
  enable_log_file_validation    = true # 로그 파일 위변조 검증용 다이제스트 (Object Lock 과 함께)

  advanced_event_selector {
    name = "Management write events only"
    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
    field_selector {
      field  = "readOnly"
      equals = ["false"]
    }
  }

  tags = { Name = "point-audit" }

  depends_on = [module.log_archive] # 버킷 정책에 이 trail 의 쓰기 허용이 먼저 들어가야 한다
}
