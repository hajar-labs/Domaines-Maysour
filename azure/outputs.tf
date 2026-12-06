output "shop_url"      { value = "https://${azurerm_linux_web_app.shop.default_hostname}" }
output "function_url"  { value = "https://${azurerm_linux_function_app.stock.default_hostname}" }
output "pg_host"       { value = azurerm_postgresql_flexible_server.pg.fqdn }
output "key_vault_uri" { value = azurerm_key_vault.kv.vault_uri }