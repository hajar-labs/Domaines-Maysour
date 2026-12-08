terraform {
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.0" }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "rg" {
  name     = "rg-coopshop"
  location = var.location
}

# ---------- PostgreSQL ----------
resource "azurerm_postgresql_flexible_server" "pg" {
  name                          = "psql-coopshop-${var.suffix}"
  resource_group_name           = azurerm_resource_group.rg.name
  location                      = coalesce(var.db_location, azurerm_resource_group.rg.location)
  version                       = "16"
  administrator_login           = "coopadmin"
  administrator_password        = var.db_password
  sku_name                      = var.db_sku
  storage_mb                    = 32768
  public_network_access_enabled = true

  lifecycle {
    ignore_changes = [zone]
  }
}

resource "azurerm_postgresql_flexible_server_database" "db" {
  name      = "coopshop"
  server_id = azurerm_postgresql_flexible_server.pg.id
}

resource "azurerm_postgresql_flexible_server_firewall_rule" "azure_services" {
  name             = "allow-azure-services"
  server_id        = azurerm_postgresql_flexible_server.pg.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}

# ---------- Key Vault ----------
# Les droits se donnent uniquement avec les ressources azurerm_key_vault_access_policy
# plus bas. Ne pas remettre de bloc access_policy ici : les deux méthodes se battent.
resource "azurerm_key_vault" "kv" {
  name                = "kv-coopshop-${var.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"
}

resource "azurerm_key_vault_secret" "db_password" {
  name         = "db-password"
  value        = var.db_password
  key_vault_id = azurerm_key_vault.kv.id
}

resource "azurerm_key_vault_secret" "aws_access_key" {
  name         = "aws-access-key-id"
  value        = var.aws_access_key_id
  key_vault_id = azurerm_key_vault.kv.id
}

resource "azurerm_key_vault_secret" "aws_secret_key" {
  name         = "aws-secret-access-key"
  value        = var.aws_secret_access_key
  key_vault_id = azurerm_key_vault.kv.id
}

# ---------- App Service (boutique) ----------
resource "azurerm_service_plan" "plan" {
  name                = "plan-coopshop"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  os_type             = "Linux"
  sku_name            = "B1"
}

resource "azurerm_linux_web_app" "shop" {
  name                = "app-coopshop-${var.suffix}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  service_plan_id     = azurerm_service_plan.plan.id
  https_only          = true

  identity {
    type = "SystemAssigned"
  }

  site_config {
    app_command_line = "gunicorn --bind=0.0.0.0 --timeout 600 app:app"

    application_stack {
      python_version = "3.11"
    }
  }

  app_settings = {
    SCM_DO_BUILD_DURING_DEPLOYMENT = "true"
    DB_HOST                        = azurerm_postgresql_flexible_server.pg.fqdn
    DB_NAME                        = "coopshop"
    DB_USER                        = "coopadmin"
    DB_PASSWORD                    = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.db_password.versionless_id})"
    AWS_ACCESS_KEY_ID              = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.aws_access_key.versionless_id})"
    AWS_SECRET_ACCESS_KEY          = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.aws_secret_key.versionless_id})"
    AWS_DEFAULT_REGION             = "eu-north-1"
    SQS_QUEUE_URL                  = var.sqs_queue_url
    IMAGE_BASE_URL                 = var.image_base_url
    ADMIN_TOKEN                    = var.admin_token
  }
}

resource "azurerm_key_vault_access_policy" "shop" {
  key_vault_id       = azurerm_key_vault.kv.id
  tenant_id          = data.azurerm_client_config.current.tenant_id
  object_id          = azurerm_linux_web_app.shop.identity[0].principal_id
  secret_permissions = ["Get", "List"]
}

# ---------- Azure Function (stock) ----------
resource "azurerm_storage_account" "func" {
  name                     = "stcoopshop${var.suffix}"
  resource_group_name      = azurerm_resource_group.rg.name
  location                 = azurerm_resource_group.rg.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
}

resource "azurerm_linux_function_app" "stock" {
  name                       = "func-coopshop-${var.suffix}"
  resource_group_name        = azurerm_resource_group.rg.name
  location                   = azurerm_resource_group.rg.location
  service_plan_id            = azurerm_service_plan.plan.id
  storage_account_name       = azurerm_storage_account.func.name
  storage_account_access_key = azurerm_storage_account.func.primary_access_key
  https_only                 = true

  identity {
    type = "SystemAssigned"
  }

  site_config {
    application_stack {
      python_version = "3.11"
    }
  }

  app_settings = {
    SCM_DO_BUILD_DURING_DEPLOYMENT = "true"
    ENABLE_ORYX_BUILD              = "true"
    DB_HOST                        = azurerm_postgresql_flexible_server.pg.fqdn
    DB_NAME                        = "coopshop"
    DB_USER                        = "coopadmin"
    DB_PASSWORD                    = "@Microsoft.KeyVault(SecretUri=${azurerm_key_vault_secret.db_password.versionless_id})"
  }
}

resource "azurerm_key_vault_access_policy" "stock" {
  key_vault_id       = azurerm_key_vault.kv.id
  tenant_id          = data.azurerm_client_config.current.tenant_id
  object_id          = azurerm_linux_function_app.stock.identity[0].principal_id
  secret_permissions = ["Get", "List"]
}