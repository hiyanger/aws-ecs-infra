data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

resource "aws_cloudfront_distribution" "main" {
  comment         = "${var.name_prefix}-cloudfront"
  enabled         = true
  is_ipv6_enabled = true
  http_version    = "http2and3"
  price_class     = "PriceClass_200"

  web_acl_id = aws_wafv2_web_acl.main.arn

  origin {
    origin_id   = "alb"
    domain_name = aws_lb.main.dns_name

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only" # 独自ドメインがなく、ALBに証明書を置けないため
      origin_ssl_protocols   = ["TLSv1.2"]
      # 停止中のAuroraが起動するまで（約15秒、長いと30秒以上）待てるようにする
      origin_read_timeout = 60
    }

    custom_header {
      name  = "X-Origin-Verify"
      value = random_password.origin_verify.result
    }
  }

  # APIを想定してキャッシュしない。静的ファイルを置くときは別のbehaviorを足す
  default_cache_behavior {
    target_origin_id         = "alb"
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  # 独自ドメインを使わず、CloudFrontの標準ドメインと証明書を使う
  viewer_certificate {
    cloudfront_default_certificate = true
  }

  # コンソールの「名前」の列に表示される
  tags = { Name = "${var.name_prefix}-cloudfront" }

  # ALBがCloudFrontからの通信を受けられる状態になってから作る
  depends_on = [aws_lb_listener_rule.from_cloudfront]
}

output "url" {
  description = "公開URL"
  value       = "https://${aws_cloudfront_distribution.main.domain_name}"
}
