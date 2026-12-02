terraform {
  required_version = "~> 1.17"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # State lives in Azure, not in git. The storage account is created once by
  # hand (see README.md, "Bootstrap") because Terraform can't store its state
  # in a resource it hasn't created yet.
  #
  # The subscription and tenant come from the ARM_SUBSCRIPTION_ID and
  # ARM_TENANT_ID environment variables, so no IDs are kept in this
  # public repository.
  backend "azurerm" {
    resource_group_name  = "rg-SeislerdeutschesWoerterbuech-prod"
    storage_account_name = "stwoerterbuechtfstate"
    container_name       = "tfstate"
    key                  = "prod.terraform.tfstate"
    use_azuread_auth     = true
  }
}
