terraform {
  backend "azurerm" {
    resource_group_name  = "rg-studynotes-tfstate"
    storage_account_name = "stnotestfi9lwqu"
    container_name       = "tfstate"
    key                  = "bootstrap.tfstate"
    use_azuread_auth     = true
  }
}
