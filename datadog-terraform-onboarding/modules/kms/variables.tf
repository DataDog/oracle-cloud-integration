variable "compartment_id" {
  type        = string
  description = "The OCID of the compartment where the vault will be created"
}

variable "tags" {
  type        = map(string)
  description = "A map of tags to assign to resources"
  default     = {}
}

variable "datadog_api_key" {
  type        = string
  description = "The API key for sending message to datadog endpoints. Empty when keys_vault_id is set."
  sensitive   = true
  default     = ""
}

variable "defined_tags" {
  type        = map(string)
  description = "Defined tags to assign to resources"
  default     = {}
}

variable "existing_home_region_vault_id" {
  type        = string
  description = "OCID of an existing home-region datadog-vault to reuse instead of creating a new one. Set this when a prior home-region vault is in PENDING_DELETION and vault quota is exhausted; the customer must cancel the deletion of the vault, the datadog-key, and the DatadogAPIKey secret so all three are usable. The existing DatadogAPIKey secret is reused as-is (its stored content is the API key the forwarder reads) — no new secret is created, because OCI holds a secret name for the full pending-deletion window. When non-null, the vault, key, and secret are read via data sources and never created."
  default     = null
}

variable "keys_vault_id" {
  type        = string
  description = "OCID of a customer vault in the home region holding ACTIVE DatadogAPIKey and DatadogAppKey secrets. When set, nothing is created and only the secrets' OCIDs are looked up."
  default     = null
}
