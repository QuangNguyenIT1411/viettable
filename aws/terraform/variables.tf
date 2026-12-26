variable "project" {
  description = "Name prefix for every resource."
  type        = string
  default     = "viettable"
}

variable "region" {
  description = "AWS region. The lab account's organization policy (SCP) only allows Sydney."
  type        = string
  default     = "ap-southeast-2"
}

variable "domain_name" {
  description = "Sub-domain delegated from Cloudflare to Route 53 with NS records."
  type        = string
  default     = "viettable.quangwp.id.vn"
}

variable "cdn_enabled" {
  description = <<-EOT
    true: dish images go through CloudFront and the S3 bucket stays private.
    false (default): this account is not yet verified for CloudFront ("Your account must be
    verified before you can add new CloudFront resources"), so images are read straight
    from S3 with a public-read bucket policy. Set true once AWS Support verifies the account.
  EOT
  type        = bool
  default     = false
}

variable "https_enabled" {
  description = <<-EOT
    false on the first apply: Route 53 zone is created, ALB listens on HTTP only.
    Add the zone's 4 NS records at Cloudflare, then apply again with true:
    ACM certificate is validated by DNS and the ALB gets HTTPS 443 (HTTP redirects to it).
  EOT
  type        = bool
  default     = false
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "instance_type" {
  description = "App container uses about 200 MB RAM (measured locally), so t3.micro fits."
  type        = string
  default     = "t3.micro"
}

variable "asg_min" {
  type    = number
  default = 2
}

variable "asg_max" {
  type    = number
  default = 4
}

variable "asg_desired" {
  description = "Initial size only (scaling changes it later). Push the first image before the full apply: see README.md."
  type        = number
  default     = 2
}

variable "cpu_target_percent" {
  description = "Target tracking: ASG adds instances when average CPU stays above this."
  type        = number
  default     = 60
}

variable "image_tag" {
  description = "Initial value of the SSM parameter holding the image tag. CI/CD changes the parameter later; Terraform ignores that drift."
  type        = string
  default     = "v1"
}

variable "db_instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "db_name" {
  type    = string
  default = "viettable"
}

variable "db_backup_retention_days" {
  description = "Free Tier accounts may only allow 1 day; raise it if the account allows."
  type        = number
  default     = 1
}

variable "redis_node_type" {
  type    = string
  default = "cache.t4g.micro"
}

variable "log_retention_days" {
  type    = number
  default = 7
}

variable "waf_rate_limit" {
  description = "Requests per client IP in any 5-minute window before WAF answers 429. Staff webs poll and the app reconnects SignalR, so keep it well above normal use."
  type        = number
  default     = 1000
}

variable "waf_allow_ips" {
  description = "IPv4 CIDRs (e.g. 1.2.3.4/32) that skip WAF rules. Used for the Phase 9 load test so the rate limit does not block it; leave empty otherwise."
  type        = list(string)
  default     = []
}

variable "alert_email" {
  description = "Email for cost (Budgets) alerts. Empty = no budget is created. Put it in terraform.tfvars (gitignored), not in code."
  type        = string
  default     = ""
}

variable "budget_limit_usd" {
  type    = number
  default = 20
}

variable "waf_enabled" {
  description = "Creates the WAF and attaches it to the ALB. Off by default to save credits; turn on near the report deadline."
  type        = bool
  default     = false
}

variable "github_repo" {
  description = "GitHub repository (owner/name) whose Actions may deploy. Empty = no CI/CD role."
  type        = string
  default     = "QuangNguyenIT1411/viettable"
}

variable "github_deploy_branch" {
  description = "Only workflows running on this branch can assume the deploy role."
  type        = string
  default     = "main"
}

variable "github_repo_immutable" {
  description = "Same repository in GitHub's immutable OIDC subject form owner@ownerId/name@repoId (seen in CloudTrail)."
  type        = string
  default     = "QuangNguyenIT1411@162775265/viettable@1415892860"
}

variable "github_deploy_environment" {
  description = "GitHub environment used by the deploy job (its OIDC subject is ...:environment:<name>)."
  type        = string
  default     = "aws"
}
