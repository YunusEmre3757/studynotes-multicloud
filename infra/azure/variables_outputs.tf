variable "azure_subscription_id" { type = string }
variable "tfstate_resource_group" { type = string }
variable "tfstate_storage_account" { type = string }

variable "ci_object_id" {
  description = "Object id of the GitHub Actions service principal (bootstrap output)"
  type        = string
}

variable "admin_object_id" {
  description = "Object id of the admin user (bootstrap output)"
  type        = string
}

variable "location" {
  type    = string
  default = "westeurope"
}

output "resource_group" { value = azurerm_resource_group.main.name }
output "static_web_app_name" { value = azurerm_static_web_app.web.name }
output "web_url" { value = "https://${azurerm_static_web_app.web.default_host_name}" }
output "function_app_name" { value = azurerm_function_app_flex_consumption.api.name }
output "api_url" { value = "https://${azurerm_function_app_flex_consumption.api.default_hostname}" }
output "entra_client_id" { value = azuread_application.app.client_id }
output "entra_tenant_id" { value = data.azurerm_client_config.current.tenant_id }
output "key_vault_name" { value = azurerm_key_vault.main.name }
