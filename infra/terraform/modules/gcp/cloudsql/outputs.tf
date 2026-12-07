# 출력 값 정의
output "instance_name" {
  description = "Cloud SQL 인스턴스 이름"
  value       = google_sql_database_instance.this.name
}
output "connection_name" {
  description = "Cloud SQL 인스턴스 커넥션 이름"
  value       = google_sql_database_instance.this.connection_name
}
output "private_ip" {
  description = "Cloud SQL 인스턴스 사설 IP"
  value       = google_sql_database_instance.this.private_ip_address
}
