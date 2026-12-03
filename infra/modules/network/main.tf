# Module network : réseau à trois segments sur deux zones (network.tf du jour 1, sans bloc provider).
#   public     : point d'entrée (répartiteur HTTPS), reçoit Internet sur 443
#   applicatif : ticketpdf (8443) et SSH, n'accepte que le segment public
#   données    : base PostgreSQL (5432), n'accepte que le segment applicatif
# Les règles référencent des groupes de sécurité, pas des plages IP :
# seul un membre du groupe source peut joindre le groupe cible.

terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

variable "azs" {
  type        = list(string)
  description = "Deux zones de disponibilité (zone a, zone b)"
}

variable "prefix" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "segments" {
  type        = map(list(string))
  description = "segment => [CIDR zone a, CIDR zone b] ; segments attendus : public, app, data"
}

variable "app_port" {
  type = number
}

variable "db_port" {
  type = number
}

locals {
  subnets = merge([
    for seg, cidrs in var.segments : {
      for i, cidr in cidrs : "${seg}-${i}" => { segment = seg, cidr = cidr, az = var.azs[i] }
    }
  ]...)
  db_port  = var.db_port
  app_port = var.app_port
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

resource "aws_subnet" "this" {
  for_each          = local.subnets
  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az
  # Aucune IP publique automatique, même dans le segment public : seul le répartiteur est exposé.
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.prefix}-${each.key}", Segment = each.value.segment }
}

# Seul le segment public a une route vers Internet ; applicatif et données n'en ont pas.
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.prefix}-igw" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "${var.prefix}-public" }
}

resource "aws_route_table_association" "public" {
  for_each       = { for k, s in local.subnets : k => s if s.segment == "public" }
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = aws_route_table.public.id
}

# --- Groupes de sécurité (sans règle intégrée : toutes les règles sont explicites ci-dessous)

resource "aws_security_group" "public" {
  name        = "${var.prefix}-public"
  description = "Segment public : HTTPS depuis Internet"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "app" {
  name        = "${var.prefix}-app"
  description = "Segment applicatif : ticketpdf, depuis le segment public uniquement"
  vpc_id      = aws_vpc.main.id
}

resource "aws_security_group" "data" {
  name        = "${var.prefix}-data"
  description = "Segment donnees : PostgreSQL, depuis le segment applicatif uniquement"
  vpc_id      = aws_vpc.main.id
}

# Public : HTTPS entrant depuis Internet, sortie uniquement vers l'applicatif.
resource "aws_vpc_security_group_ingress_rule" "public_https" {
  security_group_id = aws_security_group.public.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "public_to_app" {
  security_group_id            = aws_security_group.public.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  # shortcut: LocalStack renvoie "<compte>/sg-..." pour le groupe référencé, d'où une fausse dérive que
  # ModifySecurityGroupRules (absent de LocalStack) ne peut pas corriger ; retirer ce lifecycle sur AWS.
  lifecycle {
    ignore_changes = [referenced_security_group_id]
  }
}

# Applicatif : 8443 et SSH depuis le public uniquement (même logique que vm/nftables.conf).
resource "aws_vpc_security_group_ingress_rule" "app_from_public" {
  for_each                     = toset(["22", tostring(local.app_port)])
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.public.id
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  # shortcut: LocalStack renvoie "<compte>/sg-..." pour le groupe référencé, d'où une fausse dérive que
  # ModifySecurityGroupRules (absent de LocalStack) ne peut pas corriger ; retirer ce lifecycle sur AWS.
  lifecycle {
    ignore_changes = [referenced_security_group_id]
  }
}

resource "aws_vpc_security_group_egress_rule" "app_to_data" {
  security_group_id            = aws_security_group.app.id
  referenced_security_group_id = aws_security_group.data.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  # shortcut: LocalStack renvoie "<compte>/sg-..." pour le groupe référencé, d'où une fausse dérive que
  # ModifySecurityGroupRules (absent de LocalStack) ne peut pas corriger ; retirer ce lifecycle sur AWS.
  lifecycle {
    ignore_changes = [referenced_security_group_id]
  }
}

# Applicatif -> API AWS (file SQS, table DynamoDB) en HTTPS.
# shortcut: 0.0.0.0/0 sur 443 faute de NAT/VPC endpoints ; à restreindre aux préfixes des endpoints en production.
resource "aws_vpc_security_group_egress_rule" "app_https_aws_api" {
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# Données : PostgreSQL depuis l'applicatif uniquement, aucune sortie.
resource "aws_vpc_security_group_ingress_rule" "data_from_app" {
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = aws_security_group.app.id
  ip_protocol                  = "tcp"
  from_port                    = local.db_port
  to_port                      = local.db_port
  # shortcut: LocalStack renvoie "<compte>/sg-..." pour le groupe référencé, d'où une fausse dérive que
  # ModifySecurityGroupRules (absent de LocalStack) ne peut pas corriger ; retirer ce lifecycle sur AWS.
  lifecycle {
    ignore_changes = [referenced_security_group_id]
  }
}

output "vpc_id" {
  value = aws_vpc.main.id
}

output "subnet_ids" {
  value = { for k, s in aws_subnet.this : k => s.id }
}

output "security_group_ids" {
  value = {
    public = aws_security_group.public.id
    app    = aws_security_group.app.id
    data   = aws_security_group.data.id
  }
}
