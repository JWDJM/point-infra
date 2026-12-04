output "web_acls" {
  description = "환경 => Web ACL 이름, 로그 그룹, ALB 연결 여부 (ARN 은 계정 ID 가 들어 있어 출력하지 않는다)"
  value = {
    for env, m in module.waf : env => {
      web_acl_name   = m.web_acl_name
      log_group_name = m.log_group_name
      associated     = m.associated
    }
  }
}
