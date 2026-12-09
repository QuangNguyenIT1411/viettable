terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }

  # State stays on this machine (aws/terraform/terraform.tfstate, gitignored).
  # It holds resource ids and the media bucket name, not the DB password:
  # RDS keeps that in its own Secrets Manager secret (manage_master_user_password).
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
    }
  }
}
