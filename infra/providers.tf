provider "azurerm" {
  features {}

  # The subscription comes from the ARM_SUBSCRIPTION_ID environment variable.

  # Shared-key access is disabled on our storage accounts; use Entra ID.
  storage_use_azuread = true
}
