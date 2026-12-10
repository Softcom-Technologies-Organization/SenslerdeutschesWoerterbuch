# Network rules for the production VM, following Softcom's NSG standard
# (Confluence: "Standardization des NSG").

data "azurerm_subnet" "prod" {
  name                 = "snet-switzerlandnorth-1"
  virtual_network_name = "vnet-switzerlandnorth"
  resource_group_name  = data.azurerm_resource_group.prod.name
}

locals {
  nsg_rules = {
    IN_Allow_HTTPS = {
      priority = 100, direction = "Inbound", access = "Allow", protocol = "Tcp"
      ports    = ["443"], source = "Internet", destination = "VirtualNetwork"
    }
    # Let's Encrypt and the redirect to HTTPS.
    IN_Allow_HTTP = {
      priority = 101, direction = "Inbound", access = "Allow", protocol = "Tcp"
      ports    = ["80"], source = "Internet", destination = "VirtualNetwork"
    }
    # The Bastion (Developer SKU) reaches the VM from this Azure address.
    IN_Allow_Bastion_SSH = {
      priority = 110, direction = "Inbound", access = "Allow", protocol = "Tcp"
      ports    = ["22"], source = "168.63.129.16", destination = "VirtualNetwork"
    }
    IN_Deny_All = {
      priority = 1000, direction = "Inbound", access = "Deny", protocol = "*"
      ports    = ["*"], source = "*", destination = "*"
    }
    OUT_Allow_Internet_HTTP-HTTPS = {
      priority = 200, direction = "Outbound", access = "Allow", protocol = "Tcp"
      ports    = ["80", "443"], source = "VirtualNetwork", destination = "Internet"
    }
    OUT_Allow_Internet_NTP = {
      priority = 201, direction = "Outbound", access = "Allow", protocol = "Udp"
      ports    = ["123"], source = "VirtualNetwork", destination = "Internet"
    }
    OUT_Allow_Internet_ICMP = {
      priority = 203, direction = "Outbound", access = "Allow", protocol = "Icmp"
      ports    = ["*"], source = "VirtualNetwork", destination = "Internet"
    }
    OUT_Allow_Internet_DNS_TCP = {
      priority = 204, direction = "Outbound", access = "Allow", protocol = "Tcp"
      ports    = ["53"], source = "VirtualNetwork", destination = "Internet"
    }
    OUT_Allow_Internet_DNS_UDP = {
      priority = 205, direction = "Outbound", access = "Allow", protocol = "Udp"
      ports    = ["53"], source = "VirtualNetwork", destination = "Internet"
    }
    OUT_Deny_All = {
      priority = 1000, direction = "Outbound", access = "Deny", protocol = "*"
      ports    = ["*"], source = "*", destination = "*"
    }
  }
}

resource "azurerm_network_security_group" "prod" {
  name                = "nsg-woerterbuech-prod"
  location            = local.location
  resource_group_name = data.azurerm_resource_group.prod.name

  dynamic "security_rule" {
    for_each = local.nsg_rules
    content {
      name                       = security_rule.key
      priority                   = security_rule.value.priority
      direction                  = security_rule.value.direction
      access                     = security_rule.value.access
      protocol                   = security_rule.value.protocol
      source_port_range          = "*"
      destination_port_ranges    = security_rule.value.ports
      source_address_prefix      = security_rule.value.source
      destination_address_prefix = security_rule.value.destination
    }
  }

  tags = local.tags
}

resource "azurerm_subnet_network_security_group_association" "prod" {
  subnet_id                 = data.azurerm_subnet.prod.id
  network_security_group_id = azurerm_network_security_group.prod.id
}
