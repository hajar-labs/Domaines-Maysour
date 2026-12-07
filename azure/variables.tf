variable "subscription_id" { type = string }

variable "location" {
  type    = string
  default = "italynorth"
}

# Région de la base seulement. null = même région que le reste.
variable "db_location" {
  type    = string
  default = null
}

variable "db_sku" {
  type    = string
  default = "B_Standard_B2s"
}

# 4 à 6 lettres minuscules/chiffres, pour rendre les noms uniques
variable "suffix" { type = string }

variable "db_password" {
  type      = string
  sensitive = true
}

variable "aws_access_key_id" {
  type      = string
  sensitive = true
  default   = "A-REMPLIR"
}

variable "aws_secret_access_key" {
  type      = string
  sensitive = true
  default   = "A-REMPLIR"
}

variable "sqs_queue_url" {
  type    = string
  default = "A-REMPLIR"
}

# Adresse publique du bucket GCP des images, sans slash final.
# Exemple : https://storage.googleapis.com/coopshop-images-sh42
variable "image_base_url" {
  type    = string
  default = ""
}

# Jeton qui active POST /admin/resend (renvoi des commandes non parties dans SQS).
# Vide = endpoint désactivé.
variable "admin_token" {
  type      = string
  sensitive = true
  default   = ""
}
