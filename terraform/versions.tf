terraform {
  required_version = ">= 1.10"

  required_providers {
    vmworkstation = {
      source  = "elsudano/vmworkstation"
      version = "= 1.1.6"
    }
  }
}

provider "vmworkstation" {
  url      = var.vmrest_url
  user     = var.vmrest_user
  password = var.vmrest_password
  https    = false # In 1.x this flag controls skipping TLS verification.
  debug    = false
}
