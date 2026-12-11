output "bucket_name" {
  description = "로그 아카이브 버킷 이름 (로그 전달 대상·Athena 테이블 위치)"
  value       = aws_s3_bucket.this.id
}

output "bucket_arn" {
  description = "로그 아카이브 버킷 ARN (Firehose 역할·Athena 권한)"
  value       = aws_s3_bucket.this.arn
}
