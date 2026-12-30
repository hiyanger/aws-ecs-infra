output "ecr_repository_url" {
  description = "イメージのpush先"
  value       = aws_ecr_repository.app.repository_url
}

output "backend_hcl" {
  description = "terraform/backend.hcl の内容"
  value       = <<-EOT
    bucket = "${aws_s3_bucket.tfstate.bucket}"
    region = "${var.region}"
  EOT
}
