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

data "external" "datadog_wif" {
  count   = var.authentication_mode == "wif" ? 1 : 0
  program = ["python3", "${path.module}/wif_exchange.py", "--terraform-external"]
  query = {
    datadog_site            = var.datadog_site
    oci_identity_domain_url = var.oci_identity_domain_url
    include_intake_key      = var.datadog_api_key == "" ? "true" : "false"
  }
}

locals {
  effective_datadog_api_key = (
    var.authentication_mode == "wif" && var.datadog_api_key == ""
    ? data.external.datadog_wif[0].result.api_key
    : var.datadog_api_key
  )
  restapi_auth_headers = (
    var.authentication_mode == "wif"
    ? {
      "Authorization" = "Bearer ${data.external.datadog_wif[0].result.access_token}"
    }
    : {
      "DD-API-KEY"         = var.datadog_api_key
      "DD-APPLICATION-KEY" = var.datadog_app_key
    }
  )
}

provider "restapi" {
  create_method         = "POST"
  update_method         = "PATCH"
  uri                   = "https://api.${var.datadog_site}"
  create_returns_object = true
  headers = merge(local.restapi_auth_headers, {
    "Content-Type" = "application/json"
    "Client-ID"    = "oci-orm-stack"
  })
}
