# App secrets. Terraform creates the empty secret only; the value
# ({"MobileJwtSigningKey": "...", "DataProtectionCertificate": "<base64 PFX>"})
# is generated on this machine and put with the AWS CLI (Phase 6), so it never enters
# Terraform code or state. The DB password lives in the RDS-managed secret.
resource "aws_secretsmanager_secret" "app" {
  name                    = "${var.project}/app"
  description             = "VietTable JWT signing key and DataProtection certificate"
  recovery_window_in_days = 0 # course project: delete immediately on destroy
}

# Image tag the instances run. CI/CD updates it, then starts an ASG instance refresh.
resource "aws_ssm_parameter" "image_tag" {
  name  = "/${var.project}/image-tag"
  type  = "String"
  value = var.image_tag

  lifecycle {
    ignore_changes = [value]
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/${var.project}/app"
  retention_in_days = var.log_retention_days
}
