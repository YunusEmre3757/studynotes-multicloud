# Bootstrap stack: run once by hand (see README).
# Creates what the CI pipeline needs before it can run:
#   - Azure Storage for the Terraform remote state of every stack
#   - GitHub Actions OIDC identities on Azure (Entra app + federated credentials) and AWS (IAM OIDC provider + role)
#   - USD budget alerts on both clouds
# Its own state is migrated into the same storage after the first apply.

terraform {
  required_version = ">= 1.6"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.20" }
    azuread = { source = "hashicorp/azuread", version = "~> 3.0" }
    aws     = { source = "hashicorp/aws", version = "~> 6.0" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "azurerm" {
  features {}
  subscription_id     = var.azure_subscription_id
  storage_use_azuread = true
}

provider "azuread" {}

provider "aws" {
  region = var.aws_region
}

data "azurerm_subscription" "current" {}
data "azuread_client_config" "current" {}
data "aws_caller_identity" "current" {}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

# ---------------- Remote state storage (Azure) ----------------
resource "azurerm_resource_group" "tfstate" {
  name     = "rg-studynotes-tfstate"
  location = var.azure_location
}

resource "azurerm_storage_account" "tfstate" {
  name                            = "stnotestf${random_string.suffix.result}"
  resource_group_name             = azurerm_resource_group.tfstate.name
  location                        = azurerm_resource_group.tfstate.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false # Entra ID auth only, no storage keys

  blob_properties {
    versioning_enabled = true
  }
}

resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tfstate.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "state_admin" {
  scope                = azurerm_storage_account.tfstate.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azuread_client_config.current.object_id
}

# ---------------- GitHub Actions identity on Azure (OIDC) ----------------
resource "azuread_application" "github" {
  display_name = "github-studynotes-ci"
  owners       = [data.azuread_client_config.current.object_id]
}

resource "azuread_service_principal" "github" {
  client_id = azuread_application.github.client_id
  owners    = [data.azuread_client_config.current.object_id]
}

locals {
  # GitHub sends the immutable subject format (owner@id/repo@id) for this repository;
  # the classic format is kept too in case the repository setting changes.
  oidc_prefixes = {
    classic   = "repo:${var.github_repo}"
    immutable = "repo:${var.github_repo_immutable}"
  }
  oidc_subjects = merge([
    for k, p in local.oidc_prefixes : {
      "main-${k}" = "${p}:ref:refs/heads/main"
      "pr-${k}"   = "${p}:pull_request"
    }
  ]...)
}

resource "azuread_application_federated_identity_credential" "github" {
  for_each       = local.oidc_subjects
  application_id = azuread_application.github.id
  display_name   = "github-${each.key}"
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = each.value
  audiences      = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "github_contributor" {
  scope                = data.azurerm_subscription.current.id
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.github.object_id
}

# Needed so the pipeline can grant the Function App access to Key Vault and storage.
resource "azurerm_role_assignment" "github_rbac_admin" {
  scope                = data.azurerm_subscription.current.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azuread_service_principal.github.object_id
}

resource "azurerm_role_assignment" "github_state" {
  scope                = azurerm_storage_account.tfstate.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azuread_service_principal.github.object_id
}

# Lets the pipeline create and manage the app registration used for user sign-in
# (only applications it owns).
data "azuread_service_principal" "msgraph" {
  client_id = "00000003-0000-0000-c000-000000000000"
}

resource "azuread_app_role_assignment" "github_graph" {
  app_role_id         = data.azuread_service_principal.msgraph.app_role_ids["Application.ReadWrite.OwnedBy"]
  principal_object_id = azuread_service_principal.github.object_id
  resource_object_id  = data.azuread_service_principal.msgraph.object_id
}

# ---------------- GitHub Actions identity on AWS (OIDC) ----------------
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "github_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for p in values(local.oidc_prefixes) : "${p}:*"]
    }
  }
}

resource "aws_iam_role" "github" {
  name               = "github-studynotes-ci"
  assume_role_policy = data.aws_iam_policy_document.github_trust.json
}

resource "aws_iam_role_policy_attachment" "github" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonS3FullAccess",
    "arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess",
    "arn:aws:iam::aws:policy/AWSLambda_FullAccess",
    "arn:aws:iam::aws:policy/CloudWatchLogsFullAccess",
    "arn:aws:iam::aws:policy/IAMFullAccess",
  ])
  role       = aws_iam_role.github.name
  policy_arn = each.value
}

# ---------------- Budget alerts ----------------
resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "studynotes-monthly-5usd"
  subscription_id = data.azurerm_subscription.current.id
  amount          = 5
  time_grain      = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    contact_emails = [var.alert_email]
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    threshold_type = "Forecasted"
    contact_emails = [var.alert_email]
  }
}

resource "aws_budgets_budget" "monthly" {
  name         = "studynotes-monthly-5usd"
  budget_type  = "COST"
  limit_amount = "5"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}
