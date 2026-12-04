# Environnement dev : FlashTicket complet sur LocalStack, assemblé à partir des trois modules.
# Cycle : terraform init, validate, plan, apply (make infra depuis la racine du dépôt).

locals {
  functions_dir = "${path.module}/../../../functions"
}

module "network" {
  source   = "../../modules/network"
  prefix   = var.prefix
  azs      = var.azs
  vpc_cidr = var.vpc_cidr
  segments = var.segments
  app_port = var.app_port
  db_port  = var.db_port
}

module "messaging" {
  source               = "../../modules/messaging"
  prefix               = var.prefix
  visibility_timeout   = var.visibility_timeout
  max_receive_count    = var.max_receive_count
  orders_table         = var.orders_table
  idempotency_table    = var.idempotency_table
  stream_shards        = var.stream_shards
  sales_stream_enabled = var.sales_stream_enabled
}

module "functions" {
  source                 = "../../modules/functions"
  create_order_bundle    = "${local.functions_dir}/create-order/dist/index.js"
  process_order_source   = "${local.functions_dir}/process-order/handler.py"
  function_url_id        = var.function_url_id
  timeout                = var.function_timeout
  batch_size             = var.batch_size
  queue_arn              = module.messaging.orders_queue_arn
  queue_url              = module.messaging.orders_queue_url
  orders_table_name      = module.messaging.orders_table_name
  orders_table_arn       = module.messaging.orders_table_arn
  idempotency_table_name = module.messaging.idempotency_table_name
  idempotency_table_arn  = module.messaging.idempotency_table_arn
  stream_name            = module.messaging.stream_name
  stream_arn             = module.messaging.stream_arn
  log_retention_days     = var.log_retention_days
}

check "visibility_covers_function" {
  assert {
    condition     = var.visibility_timeout >= 6 * var.function_timeout
    error_message = "visibility_timeout doit valoir au moins 6 fois function_timeout."
  }
}
