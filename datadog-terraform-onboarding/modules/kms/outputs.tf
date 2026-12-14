output "api_key_secret_id" {
  description = "The secret OCID for the API key (created on the create path, reused on the reuse path, the customer's DatadogAPIKey on the keys-vault path)"
  value = (
    local.reuse_vault ? local.existing_secret_id :
    local.keys_from_vault ? local.keys_vault_secret_ids["DatadogAPIKey"] :
    oci_vault_secret.api_key[0].id
  )
}

output "app_key_secret_id" {
  description = "The secret OCID for the application key on the keys-vault path; null otherwise"
  value       = local.keys_from_vault ? local.keys_vault_secret_ids["DatadogAppKey"] : null
}

output "vault_id" {
  description = "The OCID of the datadog-vault (created or reused)"
  value       = local.vault_id
}

output "key_id" {
  description = "The OCID of the datadog-key (created or reused)"
  value       = local.key_id
}

output "reused_vault" {
  description = "True when an existing vault was reused instead of created"
  value       = local.reuse_vault
}
