terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 8.1"
    }
    restapi = {
      source  = "Mastercard/restapi"
      version = "~> 1.20"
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
    "Client-ID"          = "terraform-advanced-onboarding"
  }
}

#*************************************
#   OCI Provider Aliases
#*************************************
# Home region provider: Used for resources that must be in home region (KMS vault)
# The region is auto-discovered from OCI API to ensure correctness regardless of
# user's ~/.oci/config settings.
provider "oci" {
  alias               = "home_region"
  region              = local.home_region_name
  config_file_profile = var.config_file_profile
}

#*************************************
#   Multi-Region Provider Aliases
#*************************************
# These provider aliases enable multi-region deployment in a single Terraform stack.
# Only regions that are subscribed will actually be deployed (count = 0 for others).
# Generated from: oci iam region list (2025-10-22)

provider "oci" {
  alias               = "af-johannesburg-1"
  region              = "af-johannesburg-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-batam-1"
  region              = "ap-batam-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-chuncheon-1"
  region              = "ap-chuncheon-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-hyderabad-1"
  region              = "ap-hyderabad-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-melbourne-1"
  region              = "ap-melbourne-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-mumbai-1"
  region              = "ap-mumbai-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-osaka-1"
  region              = "ap-osaka-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-seoul-1"
  region              = "ap-seoul-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-singapore-1"
  region              = "ap-singapore-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-singapore-2"
  region              = "ap-singapore-2"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-sydney-1"
  region              = "ap-sydney-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-tokyo-1"
  region              = "ap-tokyo-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ca-montreal-1"
  region              = "ca-montreal-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ca-toronto-1"
  region              = "ca-toronto-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-amsterdam-1"
  region              = "eu-amsterdam-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-frankfurt-1"
  region              = "eu-frankfurt-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-madrid-1"
  region              = "eu-madrid-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-marseille-1"
  region              = "eu-marseille-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-milan-1"
  region              = "eu-milan-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-paris-1"
  region              = "eu-paris-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-stockholm-1"
  region              = "eu-stockholm-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-zurich-1"
  region              = "eu-zurich-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "il-jerusalem-1"
  region              = "il-jerusalem-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "me-abudhabi-1"
  region              = "me-abudhabi-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "me-dubai-1"
  region              = "me-dubai-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "me-jeddah-1"
  region              = "me-jeddah-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "me-riyadh-1"
  region              = "me-riyadh-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "mx-monterrey-1"
  region              = "mx-monterrey-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "mx-queretaro-1"
  region              = "mx-queretaro-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "sa-bogota-1"
  region              = "sa-bogota-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "sa-santiago-1"
  region              = "sa-santiago-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "sa-saopaulo-1"
  region              = "sa-saopaulo-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "sa-valparaiso-1"
  region              = "sa-valparaiso-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "sa-vinhedo-1"
  region              = "sa-vinhedo-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "uk-cardiff-1"
  region              = "uk-cardiff-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "uk-london-1"
  region              = "uk-london-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-ashburn-1"
  region              = "us-ashburn-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-chicago-1"
  region              = "us-chicago-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-phoenix-1"
  region              = "us-phoenix-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-sanjose-1"
  region              = "us-sanjose-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-turin-1"
  region              = "eu-turin-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "eu-madrid-3"
  region              = "eu-madrid-3"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "af-casablanca-1"
  region              = "af-casablanca-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "ap-kulai-2"
  region              = "ap-kulai-2"
  config_file_profile = var.config_file_profile
}

#*************************************
#   US Government Cloud (OC2) & US Defense Cloud (OC3) Provider Aliases
#*************************************
# These enable deployment to Gov/DoD tenancies (tenancy OCID prefixed with
# ocid1.tenancy.oc2. or ocid1.tenancy.oc3.). Only regions that are subscribed
# will actually be deployed (count = 0 for others), so declaring these aliases
# is safe for commercial tenancies too — they simply go unused.
# Regions: https://docs.oracle.com/iaas/Content/gov-cloud/govfedramp.htm

provider "oci" {
  alias               = "us-langley-1"
  region              = "us-langley-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-luke-1"
  region              = "us-luke-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-gov-ashburn-1"
  region              = "us-gov-ashburn-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-gov-chicago-1"
  region              = "us-gov-chicago-1"
  config_file_profile = var.config_file_profile
}

provider "oci" {
  alias               = "us-gov-phoenix-1"
  region              = "us-gov-phoenix-1"
  config_file_profile = var.config_file_profile
}
