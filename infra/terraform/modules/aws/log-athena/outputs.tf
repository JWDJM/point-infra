output "workgroup_name" {
  description = "Athena 워크그룹 이름"
  value       = aws_athena_workgroup.this.name
}

output "database_name" {
  description = "Glue 데이터베이스 이름"
  value       = aws_glue_catalog_database.this.name
}

output "table_names" {
  description = "만든 테이블 이름"
  value       = sort(keys(aws_glue_catalog_table.this))
}
