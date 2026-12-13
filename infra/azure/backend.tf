# Remote state in Azure Storage (Entra ID auth, no storage keys).
# resource_group_name and storage_account_name are passed with -backend-config (see README).
terraform {
  backend "azurerm" {
    container_name   = "tfstate"
    key              = "azure.tfstate"
    use_azuread_auth = true
  }
}
