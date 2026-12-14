#*************************************
#         TF auth Requirements
#*************************************

# DEPLOYMENT COMPARTMENT: Where Datadog resources (vault, functions, VCNs) will be deployed.
# If null, a new compartment named 'Datadog' will be created under the tenancy root.
# If set, uses that existing compartment for all Datadog resources.
variable "resource_compartment_ocid" {
  type        = string
  description = "OCID of the compartment to create or use for Datadog resources. If null, a compartment named 'Datadog' will be created in the tenancy."
  default     = null
}

variable "tenancy_ocid" {
  type        = string
  description = "OCI tenant OCID, more details can be found at https://docs.cloud.oracle.com/en-us/iaas/Content/API/Concepts/apisigningkey.htm#five"
}

variable "current_user_ocid" {
  type        = string
  description = "The OCID of the current user executing the terraform script"
}

#*************************************
#         Datadog Variables
#*************************************

variable "datadog_api_key" {
  type        = string
  description = "The API key for sending message to datadog endpoints. Leave empty to read the keys from the vault in existing_home_region_vault_id."
  sensitive   = true
  default     = ""
  nullable    = false
}

variable "datadog_app_key" {
  type        = string
  description = "The APP key for establishing integration with Datadog. Leave empty to read the keys from the vault in existing_home_region_vault_id."
  sensitive   = true
  default     = ""
  nullable    = false
}

variable "datadog_site" {
  type        = string
  description = "The Datadog site to send data to (e.g., datadoghq.com, datadoghq.eu)"
}

variable "custom_datadog_site" {
  type        = string
  description = "Optional custom intake host base (e.g. customerA.mrf.datadoghq.com). Only set if DNS-failover is optin for the customer org"
  default     = ""
}

#*************************************
#         Advanced Usage Variables
#*************************************

variable "subnet_ocids" {
  type        = string
  description = "Multiline string of subnet OCIDs (one per line) to use for the Datadog infrastructure. Each subnet OCID should be in the format: ocid1.subnet.oc[0-9].*"
  default     = ""
}

variable "existing_user_id" {
  type        = string
  description = "The OCID of the existing user to use for DDOG authentication"
  default     = null
}

variable "existing_group_id" {
  type        = string
  description = "The OCID of the existing group to use for DDOG authentication"
  default     = null
}

variable "logs_enabled" {
  type        = bool
  description = "Indicates if logs should be enabled/disabled"
  default     = true
}

variable "logs_only" {
  type        = bool
  description = "Indicates if the integration should be created with metric and resource collection disabled, but available"
  default     = false
}

variable "domain_id" {
  type        = string
  description = "The OCID of the Identity Domain to use for the Datadog QuickStart stack"
  default     = null
}

variable "user_email" {
  type        = string
  description = "Email address where you want OCI to send you notifications about the created user."
  default     = null
}

variable "events_collection_enabled" {
  type        = bool
  description = "Indicates if event collection (OCI Events Service) should be enabled"
  default     = false
}

variable "defined_tags" {
  type        = string
  description = "Defined tags to apply to all created resources. One entry per line in the format namespace.key:value (e.g. CostCenter.Environment:prod). Leave blank unless your tenancy has mandatory tag defaults."
  default     = ""
}

variable "config_file_profile" {
  type        = string
  description = "Oracle CLI config file profile name to be used for provider configurations."
  default     = "DEFAULT"
}

variable "enable_regional_vaults" {
  type        = bool
  description = "Create a regional Vault, Key, and Secret in each subscribed region so that region's forwarder reads its API key locally instead of crossing to the home region. Existing customers must explicitly set this to true to opt in; the default is false to preserve prior behavior."
  default     = false
}

variable "existing_home_region_vault_id" {
  type        = string
  description = <<-EOT
    OCID of an existing vault in the home region. What it is used for depends on whether datadog_api_key and datadog_app_key are set:

    1. Keys NOT set (vault flow): the vault holds the Datadog keys, so they never enter the Terraform variables, plan or state. It can have any name and be in any compartment, and must hold two ACTIVE secrets in its own compartment: DatadogAPIKey (your Datadog API key) and DatadogAppKey (your Datadog application key). Terraform only looks up their OCIDs; the forwarders read DatadogAPIKey when they run, and modules/integration/register_tenancy.sh reads both with the OCI CLI to register the tenancy with Datadog (and remove it on destroy). No vault is created, and enable_regional_vaults must stay off.

    2. Keys set (recovery): reuse a previous install's datadog-vault instead of creating a new one, for when that vault is in PENDING_DELETION and the tenancy has no spare virtual-vault-count quota. First cancel the deletion of the datadog-vault, of the datadog-key inside it, and of its DatadogAPIKey secret. The existing DatadogAPIKey secret is reused as-is (OCI holds a secret name for the full pending-deletion window, so a new one would be rejected). Regional vaults still fall back to this vault when their own quota is exhausted.

    Either way no vault is created, so the vault-quota precheck is skipped. Leave blank for normal installs.
  EOT
  default     = null
}
