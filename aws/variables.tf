variable "region" {
  description = "Région AWS"
  type        = string
  default     = "eu-north-1"
}

variable "vpc_cidr" {
  description = "Plage d'adresses du VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "Plage d'adresses du subnet public (Odoo)"
  type        = string
  default     = "10.0.1.0/24"
}

variable "name_prefix" {
  description = "Préfixe des noms de ressources"
  type        = string
  default     = "domaines-maysour"
}
