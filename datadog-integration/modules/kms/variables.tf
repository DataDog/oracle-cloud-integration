variable "compartment_id" {
  type        = string
  description = "The OCID of the compartment where the vault will be created"
}

variable "tags" {
  type        = map(string)
  description = "A map of freeform tags to assign to resources"
  default     = {}
}

variable "defined_tags" {
  type        = map(string)
  description = "A map of defined tags to assign to resources"
  default     = {}
}

variable "datadog_api_key" {
  type        = string
  description = "The API key for sending message to datadog endpoints"
  sensitive   = true
}

variable "existing_home_region_vault_id" {
  type        = string
  description = "OCID of an existing home-region vault to reuse instead of creating datadog-vault: either a prior datadog-vault being recovered (cancel the deletion of the vault and of its DatadogAPIKey secret first) or the customer's own vault holding the Datadog keys. It must be ACTIVE and hold an ACTIVE DatadogAPIKey secret, which is reused as-is (its stored content is the API key the forwarder reads); no secret is created, because OCI holds a secret name for the full pending-deletion window. When non-null, the vault and its secrets are read via data sources and never created."
  default     = null
}
