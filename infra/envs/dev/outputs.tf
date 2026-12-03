output "create_order_url" {
  description = "Adresse de create-order : TARGET_URL de la sonde orders-probe"
  value       = module.functions.create_order_url
}

output "orders_queue_url" {
  value = module.messaging.orders_queue_url
}

output "vpc_id" {
  value = module.network.vpc_id
}

output "security_group_ids" {
  value = module.network.security_group_ids
}
