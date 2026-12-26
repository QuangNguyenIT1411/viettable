# Monthly cost alert by email. Budgets are free for the first 2 per account
# (the account already has "My Zero-Spend Budget").
# include_credit = false: the account runs on promotional credits, so with credits
# counted the actual cost would stay near 0 and the alert would never fire.

resource "aws_budgets_budget" "monthly" {
  count        = var.alert_email == "" ? 0 : 1
  name         = "${var.project}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_types {
    include_credit = false
    include_refund = false
  }

  dynamic "notification" {
    for_each = [50, 80]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }

  # December demonstration. The USD 20 budget remains unchanged. These two extra
  # spend checkpoints use the Dec 26 snapshot ($84.09 gross, $55.87 credits left).
  # They are not a real-time credit balance or a cap on billable usage.
  dynamic "notification" {
    for_each = [105, 120]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "ABSOLUTE_VALUE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}
