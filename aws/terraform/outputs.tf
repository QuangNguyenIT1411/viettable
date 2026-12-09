output "route53_name_servers" {
  description = "Add these as 4 NS records for the sub-domain at Cloudflare (DNS only, not proxied)."
  value       = aws_route53_zone.app.name_servers
}

output "app_url" {
  value = var.https_enabled ? "https://${var.domain_name}" : "http://${aws_lb.app.dns_name}"
}

output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "image_tag_parameter" {
  value = aws_ssm_parameter.image_tag.name
}

output "media_bucket" {
  value = aws_s3_bucket.media.bucket
}

output "media_base_url" {
  value = local.media_base_url
}

output "app_secret_arn" {
  value = aws_secretsmanager_secret.app.arn
}

output "db_secret_arn" {
  value = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "db_endpoint" {
  value = aws_db_instance.main.address
}

output "redis_endpoint" {
  value = aws_elasticache_replication_group.main.primary_endpoint_address
}

output "asg_name" {
  value = aws_autoscaling_group.app.name
}

output "waf_web_acl_arn" {
  value = var.waf_enabled ? aws_wafv2_web_acl.app[0].arn : null
}

output "github_deploy_role_arn" {
  description = "Put this in the GitHub repository variable AWS_DEPLOY_ROLE_ARN."
  value       = var.github_repo == "" ? null : aws_iam_role.github_deploy[0].arn
}

output "app_target_group_arn" {
  value = aws_lb_target_group.app.arn
}
