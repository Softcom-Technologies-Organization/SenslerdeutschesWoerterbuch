# Where Azure sends alerts: the team's Teams channel, through its email
# address. Alert rules point to this action group; each alert sends one
# message when it fires and one when it resolves.

resource "azurerm_monitor_action_group" "teams" {
  name                = "ag-woerterbuech-prod-teams"
  resource_group_name = data.azurerm_resource_group.prod.name
  short_name          = "wb-prod"

  email_receiver {
    name                    = "teams-channel"
    email_address           = var.alert_email
    use_common_alert_schema = true
  }

  tags = local.tags
}

# --- What is watched --------------------------------------------------------

data "azurerm_virtual_machine" "qa" {
  name                = "qa"
  resource_group_name = data.azurerm_resource_group.prod.name
}

data "azurerm_recovery_services_vault" "prod" {
  name                = "defaultVault140"
  resource_group_name = data.azurerm_resource_group.prod.name
}

# --- VM alerts ----------------------------------------------------------------

resource "azurerm_monitor_metric_alert" "vm_unavailable" {
  name                = "alert-woerterbuech-prod-vm-unavailable"
  resource_group_name = data.azurerm_resource_group.prod.name
  scopes              = [data.azurerm_virtual_machine.qa.id]
  description         = "The production VM has been unavailable (stopped, rebooting or failing) for 5 minutes."
  severity            = 1 # error
  frequency           = "PT1M"
  window_size         = "PT5M"

  criteria {
    metric_namespace = "Microsoft.Compute/virtualMachines"
    metric_name      = "VmAvailabilityMetric"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 1
  }

  action {
    action_group_id = azurerm_monitor_action_group.teams.id
  }

  tags = local.tags
}

resource "azurerm_monitor_metric_alert" "vm_cpu_high" {
  name                = "alert-woerterbuech-prod-vm-cpu-high"
  resource_group_name = data.azurerm_resource_group.prod.name
  scopes              = [data.azurerm_virtual_machine.qa.id]
  description         = "The production VM's CPU has averaged above 90% for 15 minutes."
  severity            = 2 # warning
  frequency           = "PT5M"
  window_size         = "PT15M"

  criteria {
    metric_namespace = "Microsoft.Compute/virtualMachines"
    metric_name      = "Percentage CPU"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 90
  }

  action {
    action_group_id = azurerm_monitor_action_group.teams.id
  }

  tags = local.tags
}

# --- Backup alerts ------------------------------------------------------------
# Azure Backup raises its own alerts when a backup job fails (the vault needs
# "job failure alerts" enabled, see README). This rule sends them to the Teams
# action group.

resource "azurerm_monitor_alert_processing_rule_action_group" "backup_to_teams" {
  name                 = "apr-woerterbuech-prod-backup-teams"
  resource_group_name  = data.azurerm_resource_group.prod.name
  scopes               = [data.azurerm_recovery_services_vault.prod.id]
  description          = "Sends Azure Backup alerts from the production vault to the Teams channel."
  add_action_group_ids = [azurerm_monitor_action_group.teams.id]

  condition {
    monitor_service {
      operator = "Equals"
      values   = ["Azure Backup"]
    }
  }

  tags = local.tags
}
