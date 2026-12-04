# Module functions : rôles IAM au moindre privilège (iam/ du jour 1, complétés), create-order et son adresse,
# process-order et son lien avec la file (ce que faisait scripts/deploy.sh).
# Les ARN des ressources arrivent par variables, depuis les sorties du module messaging.

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}

variable "create_order_bundle" {
  type        = string
  description = "Fichier JS produit par esbuild (npm run build dans functions/create-order)"
}

variable "process_order_source" {
  type        = string
  description = "handler.py de process-order"
}

variable "function_url_id" {
  type        = string
  default     = null
  description = "LocalStack uniquement : identifiant fixe de l'adresse de create-order"
}

variable "timeout" {
  type = number
}

variable "batch_size" {
  type = number
}

variable "queue_arn" {
  type = string
}

variable "queue_url" {
  type = string
}

variable "orders_table_name" {
  type = string
}

variable "orders_table_arn" {
  type = string
}

variable "idempotency_table_name" {
  type = string
}

variable "idempotency_table_arn" {
  type = string
}

variable "stream_name" {
  type        = string
  default     = null
  description = "null hors fenêtre de vente : pas de STREAM_NAME, pas de droit kinesis:PutRecord"
}

variable "stream_arn" {
  type    = string
  default = null
}

variable "log_retention_days" {
  type        = number
  description = "Levier coût (jour 4) : rétention des journaux des fonctions (sans groupe déclaré, elle est illimitée)"
}

# --- Journaux : groupes créés AVANT les fonctions (depends_on), sinon Lambda les crée sans rétention

resource "aws_cloudwatch_log_group" "fn" {
  for_each          = toset(["create-order", "process-order"])
  name              = "/aws/lambda/${each.key}"
  retention_in_days = var.log_retention_days
}

# --- Rôles : une identité par fonction, chacune limitée à ce qu'elle fait vraiment

data "aws_iam_policy_document" "assume_lambda" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "logs" {
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:*:*:log-group:/aws/lambda/*"]
  }
}

data "aws_iam_policy_document" "create_order" {
  source_policy_documents = [data.aws_iam_policy_document.logs.json]
  statement {
    sid       = "PublishOrderToQueue"
    actions   = ["sqs:SendMessage"]
    resources = [var.queue_arn]
  }
}

data "aws_iam_policy_document" "process_order" {
  source_policy_documents = [data.aws_iam_policy_document.logs.json]
  statement {
    sid       = "ConsumeOrderQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueAttributes"]
    resources = [var.queue_arn]
  }
  statement {
    sid       = "WriteOrderTable"
    actions   = ["dynamodb:PutItem"]
    resources = [var.orders_table_arn]
  }
  statement {
    # réservation conditionnelle, relecture après conflit, passage à DONE
    sid       = "IdempotencyKeys"
    actions   = ["dynamodb:PutItem", "dynamodb:GetItem", "dynamodb:UpdateItem"]
    resources = [var.idempotency_table_arn]
  }
  dynamic "statement" {
    for_each = var.stream_arn == null ? [] : [var.stream_arn]
    content {
      sid       = "PublishSale"
      actions   = ["kinesis:PutRecord"]
      resources = [statement.value]
    }
  }
}

resource "aws_iam_role" "create_order" {
  name               = "create-order"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

resource "aws_iam_role_policy" "create_order" {
  name   = "create-order"
  role   = aws_iam_role.create_order.id
  policy = data.aws_iam_policy_document.create_order.json
}

resource "aws_iam_role" "process_order" {
  name               = "process-order"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

resource "aws_iam_role_policy" "process_order" {
  name   = "process-order"
  role   = aws_iam_role.process_order.id
  policy = data.aws_iam_policy_document.process_order.json
}

# --- create-order : API HTTP (Function URL) qui publie dans la file

data "archive_file" "create_order" {
  type        = "zip"
  source_file = var.create_order_bundle
  output_path = "${path.root}/build/create-order.zip"
}

resource "aws_lambda_function" "create_order" {
  function_name    = "create-order"
  role             = aws_iam_role.create_order.arn
  runtime          = "nodejs20.x"
  handler          = "index.handler"
  filename         = data.archive_file.create_order.output_path
  source_code_hash = data.archive_file.create_order.output_base64sha256
  timeout          = var.timeout
  depends_on       = [aws_cloudwatch_log_group.fn]
  environment {
    variables = { QUEUE_URL = var.queue_url }
  }
  # LocalStack : identifiant fixe de la Function URL, pour que l'adresse (TARGET_URL de la sonde, dans Git)
  # survive à une reconstruction. Sans effet sur AWS.
  tags = var.function_url_id == null ? {} : { _custom_id_ = var.function_url_id }
}

resource "aws_lambda_function_url" "create_order" {
  function_name      = aws_lambda_function.create_order.function_name
  authorization_type = "NONE"
}

# --- process-order : consommateur de la file

data "archive_file" "process_order" {
  type        = "zip"
  source_file = var.process_order_source
  output_path = "${path.root}/build/process-order.zip"
}

resource "aws_lambda_function" "process_order" {
  function_name    = "process-order"
  role             = aws_iam_role.process_order.arn
  runtime          = "python3.12"
  handler          = "handler.handler"
  filename         = data.archive_file.process_order.output_path
  source_code_hash = data.archive_file.process_order.output_base64sha256
  timeout          = var.timeout
  depends_on       = [aws_cloudwatch_log_group.fn]
  environment {
    variables = merge(
      { TABLE_ORDERS = var.orders_table_name, TABLE_IDEMPOTENCY = var.idempotency_table_name },
      var.stream_name == null ? {} : { STREAM_NAME = var.stream_name },
    )
  }
}

# Lien file -> fonction, avec échecs partiels (seuls les messages en échec reviennent dans la file).
resource "aws_lambda_event_source_mapping" "orders" {
  event_source_arn        = var.queue_arn
  function_name           = aws_lambda_function.process_order.arn
  batch_size              = var.batch_size
  function_response_types = ["ReportBatchItemFailures"]
}

output "create_order_url" {
  value = aws_lambda_function_url.create_order.function_url
}

output "function_names" {
  value = [aws_lambda_function.create_order.function_name, aws_lambda_function.process_order.function_name]
}
