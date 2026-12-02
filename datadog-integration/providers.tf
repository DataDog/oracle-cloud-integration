terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 8.1"
    }
    restapi = {
      source  = "Mastercard/restapi"
      version = "1.20.0"
    }
    external = {
      source  = "hashicorp/external"
      version = ">= 2.0"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

# In the vault flow (see key_source.tf) both keys are null and this provider is
# not used: register_tenancy.sh registers the tenancy instead.
provider "restapi" {
  create_method         = "POST"
  update_method         = "PATCH"
  uri                   = "https://api.${var.datadog_site}"
  create_returns_object = true
  headers = {
    "DD-API-KEY"         = var.datadog_api_key != null ? var.datadog_api_key : ""
    "DD-APPLICATION-KEY" = var.datadog_app_key != null ? var.datadog_app_key : ""
    "Content-Type"       = "application/json"
    "Client-ID"          = "oci-orm-stack"
  }
}
