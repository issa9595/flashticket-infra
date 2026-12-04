variable "region" {
  type    = string
  default = "eu-west-3"
}

variable "localstack_endpoint" {
  type    = string
  default = "http://localhost:4566"
}

variable "prefix" {
  type    = string
  default = "flashticket"
}

# --- Réseau (jour 1)

variable "azs" {
  type    = list(string)
  default = ["eu-west-3a", "eu-west-3b"]
}

variable "vpc_cidr" {
  type    = string
  default = "10.0.0.0/16"
}

variable "segments" {
  type = map(list(string))
  default = {
    public = ["10.0.1.0/24", "10.0.11.0/24"]
    app    = ["10.0.2.0/24", "10.0.12.0/24"]
    data   = ["10.0.3.0/24", "10.0.13.0/24"]
  }
}

variable "app_port" {
  type    = number
  default = 8443
}

variable "db_port" {
  type    = number
  default = 5432
}

# --- Messagerie (jour 2)

variable "function_timeout" {
  type    = number
  default = 10
}

variable "visibility_timeout" {
  type    = number
  default = 60 # >= 6 x function_timeout
}

variable "max_receive_count" {
  type    = number
  default = 3
}

variable "orders_table" {
  type    = string
  default = "orders"
}

variable "idempotency_table" {
  type    = string
  default = "idempotency"
}

variable "stream_shards" {
  type    = number
  default = 1
}

variable "batch_size" {
  type    = number
  default = 10
}

variable "function_url_id" {
  type        = string
  default     = "flashticket-create-order"
  description = "LocalStack : identifiant fixe de l'adresse de create-order (null sur AWS)"
}

# --- Leviers de coût (jour 4)

variable "sales_stream_enabled" {
  type        = bool
  default     = false
  description = "true pendant la fenêtre de vente (terraform apply -var sales_stream_enabled=true 1 h avant, false 1 h après)"
}

variable "log_retention_days" {
  type    = number
  default = 7
}
