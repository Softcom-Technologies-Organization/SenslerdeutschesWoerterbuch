locals {
  location = "switzerlandnorth"

  # Applied to every resource Terraform creates.
  tags = {
    Env        = "prod"
    Approver   = var.approver
    CostCenter = "Infrastructure Softcom"
    ManagedBy  = "Terraform"
  }
}

# The resource group itself was created by hand before Terraform was set up.
# It is read here, not managed, so Terraform can never delete it.
data "azurerm_resource_group" "prod" {
  name = "rg-SeislerdeutschesWoerterbuech-prod"
}
