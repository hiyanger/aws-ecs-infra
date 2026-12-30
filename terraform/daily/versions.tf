terraform {
  required_version = "1.17.3"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.75.0"
    }
    # 2段目でパスワードを作るときに使う（この宣言は1か所にしか書けない）
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
  }

  # bucket と region は -backend-config=../backend.hcl で渡す
  backend "s3" {
    key          = "daily/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  # このproviderで作る全リソースに付くタグ
  default_tags {
    tags = {
      Project    = var.name_prefix
      Layer      = "daily"
      ManagedBy  = "terraform"
      Repository = "aws-ecs-infra"
    }
  }
}
