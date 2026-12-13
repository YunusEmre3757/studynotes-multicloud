variable "aws_region" {
  type    = string
  default = "eu-central-1"
}

output "aws_region" { value = var.aws_region }
output "bucket_name" { value = aws_s3_bucket.notes.bucket }
output "table_name" { value = aws_dynamodb_table.notes.name }
output "lambda_name" { value = aws_lambda_function.processor.function_name }

# Read by the Azure stack (remote state) and stored in Key Vault, never printed.
output "azure_api_access_key_id" {
  value     = aws_iam_access_key.azure_api.id
  sensitive = true
}

output "azure_api_secret_access_key" {
  value     = aws_iam_access_key.azure_api.secret
  sensitive = true
}
