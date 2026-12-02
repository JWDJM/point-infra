output "name_servers" {
  description = "가비아 네임서버 설정에 넣을 값 (4개)"
  value       = aws_route53_zone.main.name_servers
}

output "zone_id" {
  description = "Route 53 hosted zone ID"
  value       = aws_route53_zone.main.zone_id
}

output "site_records" {
  description = "만들어진 주소 레코드 (환경 => FQDN). ALB 가 없는 환경은 빠진다"
  value       = { for env, r in aws_route53_record.site : env => r.fqdn }
}
