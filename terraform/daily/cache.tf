# ElastiCache（Valkey）。通信の流れ: ECSタスク → Valkey

resource "aws_security_group" "cache" {
  name        = "${var.name_prefix}-cache"
  description = "ElastiCache Valkey"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${var.name_prefix}-cache" }
}

# ECSタスクからだけ接続できるようにする
resource "aws_vpc_security_group_ingress_rule" "cache_from_app" {
  security_group_id            = aws_security_group.cache.id
  description                  = "From ECS tasks"
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
}

resource "aws_elasticache_subnet_group" "main" {
  name       = "${var.name_prefix}-cache"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_elasticache_replication_group" "main" {
  replication_group_id = "${var.name_prefix}-valkey"
  description          = "${var.name_prefix} Valkey"
  engine               = "valkey"
  engine_version       = "8.2"
  node_type            = "cache.t4g.micro"
  port                 = 6379

  # 最小構成の1ノード。壊れたときに切り替わる相手はいない
  num_cache_clusters         = 1
  automatic_failover_enabled = false

  subnet_group_name  = aws_elasticache_subnet_group.main.name
  security_group_ids = [aws_security_group.cache.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true # 接続にはTLSが必要になる

  # 毎日削除して作り直すため、バックアップは取らない
  snapshot_retention_limit = 0
  apply_immediately        = true
}
