# Azure stack: web front end, API, secrets and the Entra ID app registration.
terraform {
  required_version = ">= 1.6"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.20" }
    azuread = { source = "hashicorp/azuread", version = "~> 3.0" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
    time    = { source = "hashicorp/time", version = "~> 0.12" }
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = true
    }
  }
  subscription_id     = var.azure_subscription_id
  storage_use_azuread = true
}

provider "azuread" {}

data "azurerm_client_config" "current" {}

# Outputs of the AWS stack (bucket, table, access key for the API).
data "terraform_remote_state" "aws" {
  backend = "azurerm"
  config = {
    resource_group_name  = var.tfstate_resource_group
    storage_account_name = var.tfstate_storage_account
    container_name       = "tfstate"
    key                  = "aws.tfstate"
    use_azuread_auth     = true
  }
}

locals {
  aws = data.terraform_remote_state.aws.outputs
}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

resource "azurerm_resource_group" "main" {
  name     = "rg-studynotes"
  location = var.location
}

# ---------------- Front end ----------------
resource "azurerm_static_web_app" "web" {
  name                = "swa-studynotes-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.swa_location
  sku_tier            = "Free"
  sku_size            = "Free"

  # Set by the deploy action when it uploads the site; not managed here.
  lifecycle {
    ignore_changes = [repository_url, repository_branch]
  }
}

# ---------------- Microsoft Entra ID app registration ----------------
# One registration for the SPA (sign-in) and the API (token audience).
resource "random_uuid" "scope_id" {}

resource "azuread_application" "app" {
  display_name     = "studynotes"
  sign_in_audience = "AzureADMyOrg"
  owners           = distinct([data.azurerm_client_config.current.object_id, var.ci_object_id, var.admin_object_id])

  api {
    requested_access_token_version = 2
    oauth2_permission_scope {
      id                         = random_uuid.scope_id.result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Access StudyNotes API"
      admin_consent_description  = "Lets the StudyNotes front end call the API as the signed-in user."
      user_consent_display_name  = "Access StudyNotes"
      user_consent_description   = "Lets StudyNotes read and upload notes as you."
    }
  }

  single_page_application {
    redirect_uris = [
      "https://${azurerm_static_web_app.web.default_host_name}/",
      "http://localhost:5500/",
    ]
  }

  # The api://<client-id> URI is managed by azuread_application_identifier_uri below.
  lifecycle {
    ignore_changes = [identifier_uris]
  }
}

resource "azuread_application_identifier_uri" "app" {
  application_id = azuread_application.app.id
  identifier_uri = "api://${azuread_application.app.client_id}"
}

resource "azuread_service_principal" "app" {
  client_id = azuread_application.app.client_id
  owners    = distinct([data.azurerm_client_config.current.object_id, var.ci_object_id, var.admin_object_id])
}

# ---------------- Monitoring ----------------
resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-studynotes-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_application_insights" "api" {
  name                = "appi-studynotes-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.location
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
}

# ---------------- Key Vault ----------------
resource "azurerm_key_vault" "main" {
  name                       = "kv-studynotes-${random_string.suffix.result}"
  resource_group_name        = azurerm_resource_group.main.name
  location                   = var.location
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
}

# Who may write secrets: the CI identity and the admin (for local runs).
resource "azurerm_role_assignment" "kv_officers" {
  for_each             = toset(distinct([var.ci_object_id, var.admin_object_id]))
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = each.value
}

resource "time_sleep" "kv_rbac" {
  depends_on      = [azurerm_role_assignment.kv_officers]
  create_duration = "60s"
}

resource "azurerm_key_vault_secret" "aws_key_id" {
  name         = "aws-access-key-id"
  value        = local.aws.azure_api_access_key_id
  key_vault_id = azurerm_key_vault.main.id
  depends_on   = [time_sleep.kv_rbac]
}

resource "azurerm_key_vault_secret" "aws_secret" {
  name         = "aws-secret-access-key"
  value        = local.aws.azure_api_secret_access_key
  key_vault_id = azurerm_key_vault.main.id
  depends_on   = [time_sleep.kv_rbac]
}

# ---------------- API: Azure Functions (Flex Consumption, scales to zero) ----------------
resource "azurerm_storage_account" "func" {
  name                            = "stnotesfn${random_string.suffix.result}"
  resource_group_name             = azurerm_resource_group.main.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false
}

resource "azurerm_storage_container" "deploy" {
  name                  = "deployment"
  storage_account_id    = azurerm_storage_account.func.id
  container_access_type = "private"
}

resource "azurerm_service_plan" "func" {
  name                = "asp-studynotes-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.location
  os_type             = "Linux"
  sku_name            = "FC1"
}

resource "azurerm_function_app_flex_consumption" "api" {
  name                = "func-studynotes-${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.location
  service_plan_id     = azurerm_service_plan.func.id
  https_only          = true

  storage_container_type      = "blobContainer"
  storage_container_endpoint  = "${azurerm_storage_account.func.primary_blob_endpoint}${azurerm_storage_container.deploy.name}"
  storage_authentication_type = "SystemAssignedIdentity"

  runtime_name           = "python"
  runtime_version        = "3.11"
  maximum_instance_count = 40
  instance_memory_in_mb  = 2048

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_insights_connection_string = azurerm_application_insights.api.connection_string
    cors {
      allowed_origins = [
        "https://${azurerm_static_web_app.web.default_host_name}",
        "http://localhost:5500",
      ]
    }
  }

  app_settings = {
    AzureWebJobsStorage__accountName = azurerm_storage_account.func.name
    # Key Vault references: the values live only in Key Vault.
    AWS_ACCESS_KEY_ID     = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=${azurerm_key_vault_secret.aws_key_id.name})"
    AWS_SECRET_ACCESS_KEY = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.main.name};SecretName=${azurerm_key_vault_secret.aws_secret.name})"
    AWS_REGION            = local.aws.aws_region
    NOTES_BUCKET          = local.aws.bucket_name
    NOTES_TABLE           = local.aws.table_name
    ENTRA_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    ENTRA_CLIENT_ID       = azuread_application.app.client_id
  }
}

resource "azurerm_role_assignment" "func_storage" {
  scope                = azurerm_storage_account.func.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_function_app_flex_consumption.api.identity[0].principal_id
}

resource "azurerm_role_assignment" "func_kv" {
  scope                = azurerm_key_vault.main.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_function_app_flex_consumption.api.identity[0].principal_id
}
