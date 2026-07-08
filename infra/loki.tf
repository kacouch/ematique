resource "aws_ecs_cluster" "loki" {
  name = "${local.name}-cluster"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_log_group" "loki_control_plane" {
  name              = "/ecs/${local.name}/loki"
  retention_in_days = 7
  tags              = local.common_tags
}

resource "aws_security_group" "loki" {
  name        = "${local.name}-loki-sg"
  description = "Security group pro Loki service"
  vpc_id      = var.vpc_id

  ingress {
    description = "Loki HTTP API"
    from_port   = 3100
    to_port     = 3100
    protocol    = "tcp"
    cidr_blocks = var.ingress_cidr_blocks
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = local.common_tags
}

resource "aws_ecs_task_definition" "loki" {
  family                   = "${local.name}-loki"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  cpu                      = var.loki_task_cpu
  memory                   = var.loki_task_memory
  execution_role_arn       = aws_iam_role.loki_task_execution.arn
  task_role_arn            = aws_iam_role.loki_task.arn

  container_definitions = jsonencode([
    {
      name      = "loki"
      image     = var.loki_image
      essential = true
      command   = ["-config.file=/etc/loki/loki-config.yaml", "-config.expand-env=true"]
      portMappings = [
        {
          containerPort = 3100
          hostPort      = 3100
          protocol      = "tcp"
        }
      ]
      environment = [
        {
          name  = "AWS_REGION"
          value = var.aws_region
        },
        {
          name  = "LOKI_S3_BUCKET"
          value = aws_s3_bucket.loki.bucket
        }
      ]
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.loki_control_plane.name
          awslogs-region        = var.aws_region
          awslogs-stream-prefix = "loki"
        }
      }
      mountPoints = [
        {
          sourceVolume  = "loki-config"
          containerPath = "/etc/loki"
          readOnly      = true
        }
      ]
    }
  ])

  volume {
    name = "loki-config"

    efs_volume_configuration {
      file_system_id     = var.config_efs_filesystem_id
      root_directory     = "/loki-config"
      transit_encryption = "ENABLED"
    }
  }

  tags = local.common_tags
}

resource "aws_ecs_service" "loki" {
  name            = "${local.name}-loki"
  cluster         = aws_ecs_cluster.loki.id
  task_definition = aws_ecs_task_definition.loki.arn
  desired_count   = var.loki_desired_count
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = var.private_subnet_ids
    security_groups  = [aws_security_group.loki.id]
    assign_public_ip = false
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  tags = local.common_tags
}
