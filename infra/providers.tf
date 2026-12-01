provider "azurerm" {
  features {}

  # The subscription comes from the ARM_SUBSCRIPTION_ID environment variable.

  # Shared-key access is disabled on our storage accounts; use Entra ID.
  storage_use_azuread = true

  # The GitHub identities only have rights on the resource group, not on the
  # subscription, so they can't register resource providers. An administrator
  # registers any namespace a new resource type needs, e.g.
  # `az provider register --namespace Microsoft.KeyVault`.
  resource_provider_registrations = "none"
}
