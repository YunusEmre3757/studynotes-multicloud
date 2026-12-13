variable "azure_subscription_id" {
  type = string
}

variable "github_repo" {
  description = "owner/name of the GitHub repository allowed to deploy"
  type        = string
  default     = "YunusEmre3757/studynotes-multicloud"
}

variable "github_repo_immutable" {
  description = "owner@id/name@id, from GET /repos/{repo}/actions/oidc/customization/sub"
  type        = string
  default     = "YunusEmre3757@201732627/studynotes-multicloud@1494964732"
}

variable "alert_email" {
  description = "Where budget alerts are sent (kept in terraform.tfvars, not committed)"
  type        = string
}

variable "azure_location" {
  type    = string
  default = "northeurope"
}

variable "aws_region" {
  type    = string
  default = "eu-north-1"
}

variable "budget_start_date" {
  description = "First day of the current month, RFC3339"
  type        = string
  default     = "2026-12-01T00:00:00Z"
}
