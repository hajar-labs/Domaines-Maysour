data "aws_availability_zones" "available" {
  state = "available"
}

# --- VPC ---
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.name_prefix}-vpc" }
}

# --- Subnet public (hébergera EC2 + Odoo) ---
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = { Name = "${var.name_prefix}-subnet-public" }
}

# --- Accès Internet ---
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = { Name = "${var.name_prefix}-igw" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${var.name_prefix}-rt-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# --- Security Group : HTTPS 443 seulement en entrée ---
resource "aws_security_group" "odoo" {
  name        = "${var.name_prefix}-odoo-sg"
  description = "Odoo : HTTPS 443 uniquement"
  vpc_id      = aws_vpc.main.id

  tags = { Name = "${var.name_prefix}-odoo-sg" }

  # Le nom change : on crée le nouveau groupe avant de supprimer l'ancien
  # (sinon la suppression échoue tant que l'instance l'utilise).
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.odoo.id
  description       = "HTTPS (Lambda, Odoo web)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# Sortie ouverte : mises à jour, SSM, S3, SES, appel de l'Azure Function
resource "aws_vpc_security_group_egress_rule" "all_out" {
  security_group_id = aws_security_group.odoo.id
  description       = "Tout le trafic sortant"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- Elastic IP fixe (associée à l'instance à l'étape suivante) ---
resource "aws_eip" "odoo" {
  domain = "vpc"

  tags = { Name = "${var.name_prefix}-odoo-eip" }
}
