# Key Vault for the production secrets (the VM's .env today).
#
# Terraform only creates the vault. Secret values are added with the Azure CLI
# so they never end up in the Terraform state, which stores every attribute in
# plain text. Access is through Azure RBAC; the role assignments are made by an
# administrator (see README.md, "Key Vault"), because the apply identity can't
# grant roles.

data "azurerm_client_config" "current" {}

resource "azurerm_key_vault" "prod" {
  name                = "kv-woerterbuech-prod"
  location            = local.location
  resource_group_name = data.azurerm_resource_group.prod.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  # Permissions through Azure RBAC roles instead of vault access policies.
  rbac_authorization_enabled = true

  # A deleted vault and its secrets can be recovered for 90 days, and purge
  # protection means nobody can wipe them for good before that. Note: once
  # enabled, purge protection can't be turned off, and the name stays
  # reserved for 90 days after a deletion.
  soft_delete_retention_days = 90
  purge_protection_enabled   = true

  tags = local.tags
}

output "key_vault_name" {
  value = azurerm_key_vault.prod.name
}

output "key_vault_uri" {
  value = azurerm_key_vault.prod.vault_uri
}
