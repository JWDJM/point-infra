output "delivery_stream_arn" {
  description = "Firehose 전달 스트림 ARN"
  value       = aws_kinesis_firehose_delivery_stream.this.arn
}

output "s3_prefix" {
  description = "로그가 쌓이는 버킷 안 경로 접두어 (아래에 UTC yyyy/MM/dd/)"
  value       = var.prefix
}
