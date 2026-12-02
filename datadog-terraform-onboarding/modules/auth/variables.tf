variable "user_name" {
  description = "The name of the user to create. Only used if existing_user_id is not provided."
  type        = string
  default     = null
}

variable "user_email" {
  description = "The email address of the current user"
  type        = string
  default     = ""
}

variable "tags" {
  description = "A map of tags to assign to the resource"
  type        = map(string)
  default     = {}
}

variable "defined_tags" {
  description = "Defined tags (flat map: Namespace.TagKey = value) for policies and Identity Domain resources"
  type        = map(string)
  default     = {}
}

variable "tenancy_id" {
  type        = string
  description = "OCI tenant OCID, more details can be found at https://docs.cloud.oracle.com/en-us/iaas/Content/API/Concepts/apisigningkey.htm#five"
}

variable "compartment_id" {
  type        = string
  description = "The OCID of the compartment for the dynamic group of all service connector resources"
}

variable "current_user_id" {
  description = "The OCID of the current user"
  type        = string
}

variable "idcs_endpoint" {
  description = "The IDCS endpoint URL for the domain"
  type        = string
}

variable "existing_user_id" {
  description = "The OCID of an existing user to use. If provided, user_name will be ignored."
  type        = string
  default     = null
}

variable "existing_group_id" {
  description = "The OCID of an existing group to use. If provided, a new group will not be created."
  type        = string
  default     = null
}

variable "user_group_name" {
  description = "The name of the user group to create"
  type        = string
  default     = null
}

variable "user_policy_name" {
  description = "The name of the user policy to create"
  type        = string
}

variable "dg_sch_name" {
  description = "The name of the dynamic group for service connector hubs"
  type        = string
}

variable "dg_fn_name" {
  description = "The name of the dynamic group for functions"
  type        = string
}

variable "dg_policy_name" {
  description = "The name of the dynamic group policy"
  type        = string
}

variable "subscribed_regions" {
  description = "List of OCI region names the tenancy is subscribed to (e.g. [\"us-ashburn-1\", \"ap-batam-1\"]). Used to grant the per-region Object Storage service principal permission to execute object lifecycle policies on Datadog-managed buckets."
  type        = list(string)
}


variable "api_key_vault_id" {
  description = "OCID of a customer-supplied vault holding the DatadogAPIKey secret. When set, the forwarding functions are allowed to read secret bundles from it, since it can be outside the Datadog compartment."
  type        = string
  default     = null
}
