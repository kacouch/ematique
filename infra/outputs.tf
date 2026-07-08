output "loki_bucket_name" {
  description = "S3 bucket pro Loki data"
  value       = aws_s3_bucket.loki.bucket
}

output "ecs_cluster_name" {
  description = "ECS cluster pro Loki"
  value       = aws_ecs_cluster.loki.name
}

output "ecs_service_name" {
  description = "ECS service pro Loki"
  value       = aws_ecs_service.loki.name
}

output "loki_security_group_id" {
  description = "Security group přidělená Loki service"
  value       = aws_security_group.loki.id
}
