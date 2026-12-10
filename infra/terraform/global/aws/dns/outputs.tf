output "name_servers" {
  description = "가비아 네임서버 설정에 넣을 값 (4개)"
  value       = aws_route53_zone.main.name_servers
}

output "zone_id" {
  description = "Route 53 hosted zone ID"
  value       = aws_route53_zone.main.zone_id
}

output "certificate_domains" {
  description = "HTTPS 인증서가 덮는 이름 (ARN 은 계정 ID 가 들어 있어 출력하지 않는다)"
  value       = concat([aws_acm_certificate.main.domain_name], tolist(aws_acm_certificate.main.subject_alternative_names))
}

output "site_records" {
  description = "만들어진 주소 레코드 (환경 => FQDN). ALB 가 없는 환경은 빠진다"
  value       = { for env, r in aws_route53_record.site : env => r.fqdn }
}

output "dnssec_ds_record" {
  description = "가비아 DNSSEC 설정에 넣을 DS 레코드 (키 태그·알고리즘·다이제스트 유형·다이제스트). 넣기 전 순서는 main.tf DNSSEC 주석 참고"
  value       = aws_route53_key_signing_key.main.ds_record
}
