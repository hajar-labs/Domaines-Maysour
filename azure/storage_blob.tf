# Remplace la partie GCP : images produits + copie des sauvegardes (Azure Blob Storage)
resource "azurerm_storage_account" "media" {
  name                            = "stmedia${var.suffix}"
  resource_group_name             = azurerm_resource_group.rg.name
  location                        = azurerm_resource_group.rg.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  allow_nested_items_to_be_public = true
}

# Images : lecture publique
resource "azurerm_storage_container" "images" {
  name                  = "images"
  storage_account_id    = azurerm_storage_account.media.id
  container_access_type = "blob"
}

resource "azurerm_storage_blob" "images" {
  for_each               = fileset("${path.module}/images", "*.jpg")
  name                   = each.value
  storage_account_name   = azurerm_storage_account.media.name
  storage_container_name = azurerm_storage_container.images.name
  type                   = "Block"
  source                 = "${path.module}/images/${each.value}"
  content_type           = "image/jpeg"
  content_md5            = filemd5("${path.module}/images/${each.value}")
}

# Copie des sauvegardes S3 : privé
resource "azurerm_storage_container" "backups_copy" {
  name                  = "backups-copy"
  storage_account_id    = azurerm_storage_account.media.id
  container_access_type = "private"
}

output "image_base_url" {
  value = "https://${azurerm_storage_account.media.name}.blob.core.windows.net/images"
}

output "backups_copy_container" {
  value = "https://${azurerm_storage_account.media.name}.blob.core.windows.net/backups-copy"
}
