# Where Azure sends alerts: the team's Teams channel, through its email
# address. Alert rules point to this action group; each alert sends one
# message when it fires and one when it resolves.

resource "azurerm_monitor_action_group" "teams" {
  name                = "ag-woerterbuech-prod-teams"
  resource_group_name = data.azurerm_resource_group.prod.name
  # Shown as the sender in SMS and email notifications; 12 characters max.
  short_name = "wb-prod"

  email_receiver {
    name                    = "teams-channel"
    email_address           = var.alert_email
    use_common_alert_schema = true
  }

  tags = local.tags
}
