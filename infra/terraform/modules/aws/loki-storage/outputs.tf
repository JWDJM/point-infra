output "bucket_name" {
  description = "Loki 버킷 이름 (30-cluster 가 Loki Application 의 bucketNames 로 넣는다)"
  value       = aws_s3_bucket.loki.id
}

output "bucket_arn" {
  description = "Loki 버킷 ARN (30-cluster 의 Loki IAM 정책)"
  value       = aws_s3_bucket.loki.arn
}
