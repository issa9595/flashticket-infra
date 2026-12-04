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
  # État local pour le TD (fichier ignoré par Git : *.tfstate*).
}

# Fournisseur AWS pointé vers LocalStack : identifiants factices, aucune vérification de compte.
provider "aws" {
  region                      = var.region
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true

  endpoints {
    sqs      = var.localstack_endpoint
    dynamodb = var.localstack_endpoint
    kinesis  = var.localstack_endpoint
    lambda   = var.localstack_endpoint
    logs     = var.localstack_endpoint
    iam      = var.localstack_endpoint
    ec2      = var.localstack_endpoint
    sts      = var.localstack_endpoint
  }
}
