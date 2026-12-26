resource "aws_launch_template" "app" {
  name_prefix   = "${var.project}-app-"
  image_id      = "ami-08db530dfbc390a60" # Canonical 099720109477, Ubuntu 24.04 amd64, Sydney 20261218
  instance_type = var.instance_type

  iam_instance_profile {
    arn = aws_iam_instance_profile.app.arn
  }

  network_interfaces {
    associate_public_ip_address = true # no NAT: public IP to reach ECR; SG still blocks inbound
    security_groups             = [aws_security_group.app.id]
  }

  # IMDSv2 only. Hop limit 2 so the container (Docker bridge) can reach the instance role.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  user_data = base64encode(templatefile("${path.module}/user-data.sh.tftpl", {
    region         = var.region
    image_repo     = aws_ecr_repository.app.repository_url
    tag_param      = aws_ssm_parameter.image_tag.name
    db_secret_arn  = aws_db_instance.main.master_user_secret[0].secret_arn
    app_secret_arn = aws_secretsmanager_secret.app.arn
    db_host        = aws_db_instance.main.address
    db_name        = var.db_name
    redis_host     = aws_elasticache_replication_group.main.primary_endpoint_address
    media_bucket   = aws_s3_bucket.media.bucket
    media_url      = local.media_base_url
    log_group      = aws_cloudwatch_log_group.app.name
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.project}-app" }
  }

}

resource "aws_autoscaling_group" "app" {
  name                = "${var.project}-app"
  min_size            = var.asg_min
  max_size            = var.asg_max
  desired_capacity    = var.asg_desired
  vpc_zone_identifier = aws_subnet.public[*].id # one subnet per AZ -> instances spread over 2 AZs
  target_group_arns   = [aws_lb_target_group.app.arn]

  health_check_type         = "ELB" # replace instances that fail /healthz
  health_check_grace_period = 420   # boot + docker install + image pull

  # Group metrics (free, 1 minute) for the dashboard: instance count during load tests.
  enabled_metrics = [
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupPendingInstances",
    "GroupTerminatingInstances",
  ]

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  # Rolling update: one instance at a time when the launch template changes
  # (CI/CD starts the same refresh after changing the image-tag parameter).
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 100
      max_healthy_percentage = 150
      instance_warmup        = 60
      auto_rollback          = true
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.project}-app"
    propagate_at_launch = true
  }

  lifecycle {
    ignore_changes = [desired_capacity] # target tracking changes it at runtime
  }
}

resource "aws_autoscaling_policy" "cpu" {
  name                   = "${var.project}-cpu-target"
  autoscaling_group_name = aws_autoscaling_group.app.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = var.cpu_target_percent
  }
}
