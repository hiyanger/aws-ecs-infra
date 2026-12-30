# 4段目で作るCloudFrontだけに教える値。プレフィックスリストだけでは他人のCloudFrontも通るため、
# このヘッダーで自分のCloudFrontからの通信かを確かめる。
# CloudFrontの設定値にはwrite-only引数がなく、この値はstateに残る。
resource "random_password" "origin_verify" {
  length  = 48
  special = false
}

resource "aws_lb" "main" {
  name               = "${var.name_prefix}-alb"
  load_balancer_type = "application"
  internal           = false
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.alb.id]

  drop_invalid_header_fields = true
  enable_deletion_protection = false

  depends_on = [aws_internet_gateway.main]
}

resource "aws_lb_target_group" "app" {
  name        = "${var.name_prefix}-app"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"
  protocol    = "HTTP"
  port        = 8080

  deregistration_delay = 30

  health_check {
    path                = "/healthz"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "main" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  # 検証用ヘッダーがない通信は拒否する（4段目まではすべて拒否になる）
  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Forbidden"
      status_code  = "403"
    }
  }
}

resource "aws_lb_listener_rule" "from_cloudfront" {
  listener_arn = aws_lb_listener.main.arn
  priority     = 1

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }

  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [random_password.origin_verify.result]
    }
  }
}

output "alb_dns_name" {
  description = "ALBのDNS名"
  value       = aws_lb.main.dns_name
}

output "target_group_arn" {
  description = "ヘルスチェックの結果を見るときに使う"
  value       = aws_lb_target_group.app.arn
}
