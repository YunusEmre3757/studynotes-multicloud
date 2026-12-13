# None of these are secrets: they are identifiers stored as GitHub repository variables.
output "tfstate_resource_group" { value = azurerm_resource_group.tfstate.name }
output "tfstate_storage_account" { value = azurerm_storage_account.tfstate.name }
output "tfstate_container" { value = azurerm_storage_container.tfstate.name }
output "azure_client_id" { value = azuread_application.github.client_id }
output "azure_ci_object_id" { value = azuread_service_principal.github.object_id }
output "azure_tenant_id" { value = data.azuread_client_config.current.tenant_id }
output "azure_subscription_id" { value = var.azure_subscription_id }
output "admin_object_id" { value = data.azuread_client_config.current.object_id }
output "aws_role_arn" { value = aws_iam_role.github.arn }
output "aws_account_id" { value = data.aws_caller_identity.current.account_id }
