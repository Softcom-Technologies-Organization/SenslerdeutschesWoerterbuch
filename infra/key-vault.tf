# Key Vault for the production secrets. Terraform only creates the vault: secret
# values are added with the Azure CLI so they stay out of the Terraform state.
# Role assignments are made by bootstrap/setup.sh (see README.md, "Key Vault").

data "azurerm_client_config" "current" {}

resource "azurerm_key_vault" "prod" {
  name                = "kv-woerterbuech-prod"
  location            = local.location
  resource_group_name = data.azurerm_resource_group.prod.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  rbac_authorization_enabled = true

  # Purge protection can't be turned off, and the name stays reserved for 90
  # days after a deletion.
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
