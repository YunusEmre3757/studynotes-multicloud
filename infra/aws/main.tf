# AWS stack: object storage, database and the event-driven function.
terraform {
  required_version = ">= 1.6"
  required_providers {
    aws     = { source = "hashicorp/aws", version = "~> 6.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.4" }
    random  = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { project = "studynotes", managed_by = "terraform" }
  }
}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

# ---------------- Private bucket for uploaded notes ----------------
resource "aws_s3_bucket" "notes" {
  bucket        = "studynotes-files-${random_string.suffix.result}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "notes" {
  bucket                  = aws_s3_bucket.notes.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "notes" {
  bucket = aws_s3_bucket.notes.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "notes" {
  bucket = aws_s3_bucket.notes.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# ---------------- Database ----------------
resource "aws_dynamodb_table" "notes" {
  name         = "studynotes-notes"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }
}

# ---------------- Lambda triggered by S3 uploads ----------------
data "archive_file" "processor" {
  type        = "zip"
  source_file = "${path.module}/../../lambda/processor.py"
  output_path = "${path.module}/build/processor.zip"
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "processor" {
  name               = "studynotes-processor"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

resource "aws_iam_role_policy_attachment" "processor_logs" {
  role       = aws_iam_role.processor.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "processor" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.notes.arn}/notes/*"]
  }
  statement {
    actions   = ["dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.notes.arn]
  }
}

resource "aws_iam_role_policy" "processor" {
  name   = "studynotes-processor"
  role   = aws_iam_role.processor.id
  policy = data.aws_iam_policy_document.processor.json
}

resource "aws_cloudwatch_log_group" "processor" {
  name              = "/aws/lambda/studynotes-processor"
  retention_in_days = 7
}

resource "aws_lambda_function" "processor" {
  function_name    = "studynotes-processor"
  role             = aws_iam_role.processor.arn
  runtime          = "python3.12"
  handler          = "processor.handler"
  filename         = data.archive_file.processor.output_path
  source_code_hash = data.archive_file.processor.output_base64sha256
  timeout          = 30
  memory_size      = 256

  environment {
    variables = { TABLE_NAME = aws_dynamodb_table.notes.name }
  }

  depends_on = [aws_cloudwatch_log_group.processor, aws_iam_role_policy_attachment.processor_logs]
}

resource "aws_lambda_permission" "s3" {
  statement_id   = "AllowS3Invoke"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.processor.function_name
  principal      = "s3.amazonaws.com"
  source_arn     = aws_s3_bucket.notes.arn
  source_account = data.aws_caller_identity.current.account_id
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket_notification" "notes" {
  bucket = aws_s3_bucket.notes.id
  lambda_function {
    lambda_function_arn = aws_lambda_function.processor.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "notes/"
  }
  depends_on = [aws_lambda_permission.s3]
}

# ---------------- Identity used by the Azure API to reach AWS ----------------
# Least privilege: only this bucket's notes/ prefix and this table.
# The access key is written to Azure Key Vault by the Azure stack.
resource "aws_iam_user" "azure_api" {
  name = "studynotes-azure-api"
}

data "aws_iam_policy_document" "azure_api" {
  statement {
    actions   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.notes.arn}/notes/*"]
  }
  statement {
    actions   = ["dynamodb:PutItem", "dynamodb:GetItem", "dynamodb:Scan", "dynamodb:DeleteItem"]
    resources = [aws_dynamodb_table.notes.arn]
  }
}

resource "aws_iam_user_policy" "azure_api" {
  name   = "studynotes-azure-api"
  user   = aws_iam_user.azure_api.name
  policy = data.aws_iam_policy_document.azure_api.json
}

resource "aws_iam_access_key" "azure_api" {
  user = aws_iam_user.azure_api.name
}
