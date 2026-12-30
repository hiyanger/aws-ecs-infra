# ECSサービスとタスク定義。
# 1/1以降はecspressoで管理するため、このファイルだけを外せるように分けている。

variable "image_tag" {
  description = "ECRにpushしたイメージのタグ"
  type        = string
  default     = "0.2.1"
}

# イメージの置き場所（persistent側で作ったもの）を名前で探す
data "aws_ecr_repository" "app" {
  name = "${var.name_prefix}-app"
}

resource "aws_ecs_task_definition" "app" {
  family                   = "${var.name_prefix}-app"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  container_definitions = jsonencode([{
    name      = "app"
    image     = "${data.aws_ecr_repository.app.repository_url}:${var.image_tag}"
    essential = true

    readonlyRootFilesystem = true

    portMappings = [{
      containerPort = 8080
      protocol      = "tcp"
    }]

    environment = [
      { name = "PORT", value = "8080" },
      { name = "DB_HOST", value = aws_rds_cluster.main.endpoint },
      { name = "DB_NAME", value = "app" },
      { name = "CACHE_HOST", value = aws_elasticache_replication_group.main.primary_endpoint_address },
    ]

    secrets = [
      { name = "DB_USERNAME", valueFrom = "${aws_secretsmanager_secret.db.arn}:username::" },
      { name = "DB_PASSWORD", valueFrom = "${aws_secretsmanager_secret.db.arn}:password::" },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.app.name
        awslogs-region        = var.region
        awslogs-stream-prefix = "app"
      }
    }
  }])
}

resource "aws_ecs_service" "app" {
  name            = "${var.name_prefix}-app"
  cluster         = aws_ecs_cluster.main.arn
  task_definition = aws_ecs_task_definition.app.arn
  launch_type     = "FARGATE"
  desired_count   = 1

  network_configuration {
    subnets          = aws_subnet.private[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = false
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name   = "app"
    container_port   = 8080
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  health_check_grace_period_seconds = 60

  # 起動に失敗したらapplyも失敗させる
  wait_for_steady_state = true
  # タスクが動いていても削除できるようにする
  force_delete = true

  # 作成時: 通信経路と権限がそろってからタスクを起動する
  # 削除時: タスクが止まるまで通信経路と権限を残す
  depends_on = [
    aws_lb_listener_rule.from_cloudfront,
    aws_iam_role_policy.read_db_secret,
    aws_iam_role_policy_attachment.task_execution,
    aws_route.private_nat,
    aws_route_table_association.private,
    aws_secretsmanager_secret_version.db,
  ]
}
