# パスワードはstateに残さない。
# 1. 一時的に生成した値をwrite-only引数でSecrets Managerに保存する
# 2. AuroraにはSecrets Managerから読み直した値を渡す
# 2で読み直すため、途中で失敗して再実行しても両者のパスワードがずれない。
ephemeral "random_password" "db" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "db" {
  name        = "${var.name_prefix}/db"
  description = "Aurora MySQL credentials"

  # 復旧待ち期間があると、削除後に同じ名前で作り直せない
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret.db.id

  secret_string_wo = jsonencode({
    username = "app_admin"
    password = ephemeral.random_password.db.result
  })
  secret_string_wo_version = 1
}

ephemeral "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret_version.db.secret_id
}

resource "aws_db_subnet_group" "main" {
  name       = "${var.name_prefix}-db"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_rds_cluster" "main" {
  cluster_identifier = "${var.name_prefix}-aurora"
  engine             = "aurora-mysql"
  engine_mode        = "provisioned"             # Serverless v2でもこの値を使う
  engine_version     = "8.0.mysql_aurora.3.10.6" # 3.10系はLTS
  database_name      = "app"

  master_username            = "app_admin"
  master_password_wo         = jsondecode(ephemeral.aws_secretsmanager_secret_version.db.secret_string)["password"]
  master_password_wo_version = aws_secretsmanager_secret_version.db.secret_string_wo_version

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  storage_encrypted      = true

  # Data API。コンソールのクエリエディタから、SQLで中身を見られるようにする
  enable_http_endpoint = true

  # 30分間接続がなければ0 ACUまで下げて止める
  serverlessv2_scaling_configuration {
    min_capacity             = 0
    max_capacity             = 1
    seconds_until_auto_pause = 1800
  }

  # 毎日削除して作り直すための設定（データは残らない）
  skip_final_snapshot      = true
  deletion_protection      = false
  delete_automated_backups = true
  backup_retention_period  = 1
  apply_immediately        = true
}

resource "aws_rds_cluster_instance" "writer" {
  identifier         = "${var.name_prefix}-aurora-1"
  cluster_identifier = aws_rds_cluster.main.id
  engine             = aws_rds_cluster.main.engine
  engine_version     = aws_rds_cluster.main.engine_version
  instance_class     = "db.serverless"

  auto_minor_version_upgrade = false
  publicly_accessible        = false
  apply_immediately          = true
}

output "db_endpoint" {
  description = "Auroraの接続先（VPCの中からだけ接続できる）"
  value       = aws_rds_cluster.main.endpoint
}
