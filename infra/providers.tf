provider "azurerm" {
  features {
    key_vault {
      # Never purge a deleted vault or its secrets when Terraform destroys
      # them: they stay recoverable for the 90-day soft-delete period.
      purge_soft_delete_on_destroy          = false
      purge_soft_deleted_secrets_on_destroy = false
      # If a vault with the same name is soft-deleted, recover it instead of
      # failing to create a new one.
      recover_soft_deleted_key_vaults = true
    }
  }

  # The subscription comes from the ARM_SUBSCRIPTION_ID environment variable.

  # Shared-key access is disabled on our storage accounts; use Entra ID.
  storage_use_azuread = true

  # The GitHub identities only have rights on the resource group, not on the
  # subscription, so they can't register resource providers. An administrator
  # registers any namespace a new resource type needs, e.g.
  # `az provider register --namespace Microsoft.KeyVault`.
  resource_provider_registrations = "none"
}
