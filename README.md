# aws-ecs-infra

ECS（Fargate）でWebアプリを動かすための基本構成を、Terraformで1段ずつ作るリポジトリです。
学習用のため、使う日だけ作り、終わったら削除する前提で設計しています。本番用ではありません。

## 全体像

```mermaid
flowchart LR
  user[利用者] -->|HTTPS| cf["④ CloudFront"]
  waf["⑥ WAF"] -.-> cf
  cf -->|HTTP + 検証用ヘッダー| alb

  subgraph vpc["① VPC"]
    subgraph public[パブリックサブネット x2]
      alb["③ ALB"]
      nat["① NAT Gateway"]
    end
    subgraph private[プライベートサブネット x2]
      ecs["③ ECS Fargate"]
      aurora[("② Aurora MySQL")]
      valkey[("⑤ ElastiCache Valkey")]
    end
  end

  alb --> ecs
  ecs --> aurora
  ecs --> valkey
  ecs --> nat
  nat --> aws["⓪ ECRなど"]
```

## 段の一覧

どの段で止めても、そこまでの構成で`plan`と`apply`が通ります。

| 段 | 作るもの | 確認すること |
|---|---|---|
| 0 | tfstate用S3、ECR | tfstateがS3に移っている |
| 1 | VPC、サブネット、NAT Gateway | NAT Gatewayが動いている |
| 2 | セキュリティグループ、Aurora | Auroraが動いている |
| 3 | ALB、ECS | ヘルスチェックがhealthyになる |
| 4 | CloudFront | ブラウザで画面と`/db`が見える |
| 5 | ElastiCache（Valkey。飛ばせる） | `/cache`で値の読み書きができる |
| 6 | WAF（後回しにできる） | 攻撃に似せた通信が拒否される |

- `terraform/persistent`: 0段目。削除しない
- `terraform/daily`: 1〜6段目。段が進むたびにファイルを足し、毎日削除する

フォルダを2つに分けているのは、毎日の`terraform destroy`でtfstateの置き場所とイメージまで消さないためです。

## 最初の準備

AWSの認証情報を設定し、`terraform/persistent`を適用してから、手元のtfstateをS3へ移します。

```bash
cd terraform/persistent
terraform init
terraform apply
terraform output -raw backend_hcl > ../backend.hcl
cp backend.tf.example backend.tf
terraform init -migrate-state -backend-config=../backend.hcl
```

続けて`terraform/daily`を初期化します。

```bash
cd ../daily
terraform init -backend-config=../backend.hcl
```

ECSを作る前に、リポジトリの直下でアプリのイメージをpushします。同じタグは上書きできません。

```bash
export AWS_REGION=ap-northeast-1 TAG=0.2.1
export REPO=$(terraform -chdir=terraform/persistent output -raw ecr_repository_url)
aws ecr get-login-password | docker login --username AWS --password-stdin "${REPO%%/*}"
docker build --platform linux/arm64 --provenance=false -t "$REPO:$TAG" app
docker push "$REPO:$TAG"
```

## 1日の終わりと翌日

毎日、`terraform/daily`を削除します。**Auroraのデータは消えます。**

```bash
cd terraform/daily
terraform destroy
```

翌日は同じフォルダで`terraform apply`を1回実行すると、前日の段まで全部作り直せます。

消し忘れの確認（何も表示されなければよい。削除直後はしばらく残って見えることがある）:

```bash
for r in ap-northeast-1 us-east-1; do
  aws resourcegroupstaggingapi get-resources --region "$r" \
    --tag-filters Key=Project,Values=ecs-demo Key=Layer,Values=daily \
    --query 'ResourceTagMappingList[].ResourceARN' --output text
done
```

## 費用がかかるリソース

東京リージョンの単価です（2026-12-29にAWSの公開価格表とWAFの料金ページで確認。税別）。通信量とリクエスト数による費用は別にかかります。

| リソース | 段 | 単価（USD） | 1時間あたり |
|---|---|---|---|
| NAT Gateway 1台 | 1 | 0.062/時間 + 0.062/GB | 0.062 |
| ALB | 3 | 0.0243/時間 + 0.008/LCU時間 | 0.024 |
| パブリックIPv4 3個（NAT 1、ALB 2） | 1、3 | 0.005/時間 | 0.015 |
| Fargate（ARM、0.25 vCPU、0.5 GB） | 3 | 0.04045/vCPU時間、0.00442/GB時間 | 0.012 |
| ElastiCache（Valkey、cache.t4g.micro 1台） | 5 | 0.020/時間 | 0.020 |
| WAF（Web ACL 1、ルール4） | 6 | 5/月 + 1/ルール/月（時間割） | 0.012 |
| Aurora Serverless v2 | 2 | 0.15/ACU時間 + ストレージ、I/O | 0〜0.15 |
| Secrets Manager | 2 | 0.40/月 | 0.001未満 |
| **合計** |  | | **約0.15〜0.30** |

CloudFrontは固定費がなく、通信量とリクエスト数の分だけです。
削除しない`persistent`の費用は、ECRとS3の保存容量の分だけです。
消し忘れて1か月動かすと、Aurora以外だけで約110 USDかかります。予算の通知は設定していないため、削除後に上の「消し忘れの確認」を実行してください。

## 学習用に簡略化している点

- NAT Gatewayは1台。置いているAZに障害が起きると、外向きの通信が止まる
- Auroraは1台で、アプリは管理ユーザーで接続する
- ElastiCacheは1台で、パスワードなしで接続する（SGでECSのタスクからの通信だけに制限し、通信は暗号化する）
- 独自ドメインを使わないため、CloudFrontからALBまでの通信は暗号化されない。検証用ヘッダーも平文で流れる
- 検証用ヘッダーの値はtfstateに残る（tfstate用S3は非公開で暗号化済み）

## 次の段階

ECSサービスの管理は、後で別リポジトリのecspressoへ移します。
