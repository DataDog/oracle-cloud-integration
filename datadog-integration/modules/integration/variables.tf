#*************************************
#         Variables for Datadog API
#*************************************

variable "datadog_api_key" {
  type        = string
  description = "The API key for identifying the Datadog org. Null in the vault flow."
  sensitive   = true
  default     = null
}

variable "datadog_app_key" {
  type        = string
  description = "The APP key for establishing integration with Datadog. Null in the vault flow."
  sensitive   = true
  default     = null
}

variable "keys_from_vault" {
  type        = bool
  description = "When true, register the tenancy with register_tenancy.sh, which reads the Datadog keys from the vault secrets below at run time, instead of with the restapi provider."
  default     = false
}

variable "api_key_secret_id" {
  type        = string
  description = "OCID of the DatadogAPIKey secret. Used only when keys_from_vault is true."
  default     = null
}

variable "app_key_secret_id" {
  type        = string
  description = "OCID of the DatadogAppKey secret. Used only when keys_from_vault is true."
  default     = null
}

variable "client_id" {
  type        = string
  description = "Value of the Client-ID header sent to the Datadog API by register_tenancy.sh. Matches the restapi provider's header."
}

variable "datadog_site" {
  type        = string
  description = "The Datadog site to send data to (e.g., datadoghq.com, datadoghq.eu)"
}

variable "private_key" {
  type        = string
  description = "The private key of the service account user for authentication"
}

variable "user_ocid" {
  type        = string
  description = "The OCID of the service account user created for authentication."
}

variable "home_region" {
  type        = string
  description = "The home region of the tenancy."
}

variable "tenancy_ocid" {
  type        = string
  description = "The OCID of the tenancy."
}

variable "subscribed_regions" {
  type        = list(string)
  description = "The list of subscribed regions"
}

variable "datadog_resource_compartment_id" {
  type        = string
  description = "The compartment id in which datadog resources are present."
}

variable "logs_enabled" {
  type        = bool
  description = "Indicates if logs should be enabled/disabled"
  default     = false
}

variable "logs_only" {
  type        = bool
  description = "Indicates if the integration should be created with metric and resource collection disabled, but available"
  default     = false
}

variable "events_collection_enabled" {
  type        = bool
  description = "Indicates if event collection (OCI Events Service) should be enabled"
  default     = false
}

variable "defined_tags" {
  type        = map(string)
  description = "OCI defined tags applied to resources (namespace.key -> value). Sent to Datadog for integration config."
  default     = {}
}
