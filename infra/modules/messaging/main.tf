# Module messaging : ce que scripts/bootstrap.sh créait au jour 2.
#   file SQS + DLQ, tables DynamoDB orders et idempotency (TTL), stream Kinesis des ventes.

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

variable "prefix" {
  type = string
}

variable "visibility_timeout" {
  type        = number
  description = "Au moins 6 fois la durée maximale de process-order"
}

variable "max_receive_count" {
  type        = number
  description = "Réceptions sans suppression avant le passage en DLQ"
}

variable "orders_table" {
  type = string
}

variable "idempotency_table" {
  type = string
}

variable "stream_shards" {
  type = number
}

variable "sales_stream_enabled" {
  type        = bool
  description = "Levier coût (jour 4) : le shard Kinesis, facturé à l'heure, n'existe que pendant la fenêtre de vente"
}

resource "aws_sqs_queue" "dlq" {
  name = "${var.prefix}-orders-dlq"
}

resource "aws_sqs_queue" "orders" {
  name                       = "${var.prefix}-orders"
  visibility_timeout_seconds = var.visibility_timeout
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = var.max_receive_count
  })
}

resource "aws_dynamodb_table" "orders" {
  name         = var.orders_table
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "orderId"
  attribute {
    name = "orderId"
    type = "S"
  }
  # Plan de reprise (dr/PLAN.md) : restauration à un instant donné sur AWS (35 jours). LocalStack (édition
  # communautaire) accepte le réglage mais pas la restauration : le TD restaure depuis dr/backup.sh.
  point_in_time_recovery {
    enabled = true
  }
}

resource "aws_dynamodb_table" "idempotency" {
  name         = var.idempotency_table
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"
  attribute {
    name = "pk"
    type = "S"
  }
  # DynamoDB efface les clés dont le champ ttl (epoch en secondes) est dépassé.
  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
}

resource "aws_kinesis_stream" "sales" {
  count       = var.sales_stream_enabled ? 1 : 0
  name        = "${var.prefix}-sales"
  shard_count = var.stream_shards
}

output "orders_queue_arn" {
  value = aws_sqs_queue.orders.arn
}

output "orders_queue_url" {
  value = aws_sqs_queue.orders.url
}

output "dlq_arn" {
  value = aws_sqs_queue.dlq.arn
}

output "orders_table_name" {
  value = aws_dynamodb_table.orders.name
}

output "orders_table_arn" {
  value = aws_dynamodb_table.orders.arn
}

output "idempotency_table_name" {
  value = aws_dynamodb_table.idempotency.name
}

output "idempotency_table_arn" {
  value = aws_dynamodb_table.idempotency.arn
}

moved {
  from = aws_kinesis_stream.sales
  to   = aws_kinesis_stream.sales[0]
}

# null hors fenêtre de vente : process-order ne publie pas
output "stream_name" {
  value = one(aws_kinesis_stream.sales[*].name)
}

output "stream_arn" {
  value = one(aws_kinesis_stream.sales[*].arn)
}
