variable "project_name" {
  description = "Prefix jmen pro zdroje"
  type        = string
  default     = "aws-loki-homework"
}

variable "environment" {
  description = "Logické prostředí"
  type        = string
  default     = "demo"
}

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "eu-central-1"
}

variable "vpc_id" {
  description = "VPC ID pro ECS service"
  type        = string
}

variable "private_subnet_ids" {
  description = "Privátní subnety pro Fargate tasks"
  type        = list(string)
}

variable "ingress_cidr_blocks" {
  description = "CIDR bloky s přístupem na Loki HTTP API"
  type        = list(string)
  default     = ["10.0.0.0/8"]
}

variable "loki_bucket_name" {
  description = "S3 bucket pro Loki chunks a index"
  type        = string
}

variable "loki_image" {
  description = "Image Loki"
  type        = string
  default     = "grafana/loki:3.1.1"
}

variable "loki_task_cpu" {
  description = "CPU pro Loki task ve Fargate"
  type        = number
  default     = 1024
}

variable "loki_task_memory" {
  description = "RAM pro Loki task ve Fargate"
  type        = number
  default     = 2048
}

variable "loki_desired_count" {
  description = "Počet Loki tasků v MVP variantě"
  type        = number
  default     = 1
}

variable "config_efs_filesystem_id" {
  description = "EFS filesystem s nahranou Loki konfigurací pro MVP"
  type        = string
}

variable "tags" {
  description = "Dodatečné tagy"
  type        = map(string)
  default     = {}
}
