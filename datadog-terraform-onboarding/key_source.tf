#*************************************
#   Where the Datadog keys come from
#*************************************
#
# Two ways to supply the Datadog API and application keys:
#   1. datadog_api_key and datadog_app_key (default): the stack stores the API
#      key in datadog-vault for the forwarders, and the restapi provider
#      registers the tenancy. The keys are in the Terraform state.
#   2. datadog_keys_vault_id ("vault flow"): both keys stay in the customer's
#      vault, in the DatadogAPIKey and DatadogAppKey secrets. module.kms only
#      looks up the secrets' OCIDs, and register_tenancy.sh reads the values at
#      apply time to register the tenancy, so no key value is saved in the
#      Terraform state or plan.

locals {
  keys_vault_given = var.datadog_keys_vault_id != null && var.datadog_keys_vault_id != ""
  # Whether a key was typed in is not secret, and these flags drive count, which
  # rejects sensitive values.
  raw_api_key_given = nonsensitive(var.datadog_api_key != "")
  raw_app_key_given = nonsensitive(var.datadog_app_key != "")
  keys_from_vault   = local.keys_vault_given && !local.raw_api_key_given && !local.raw_app_key_given
}

resource "terraform_data" "datadog_key_source_validation" {
  lifecycle {
    precondition {
      condition     = local.raw_api_key_given == local.raw_app_key_given
      error_message = "Set both datadog_api_key and datadog_app_key, or neither. To read both keys from a vault instead, leave both empty and set datadog_keys_vault_id."
    }
    precondition {
      condition     = local.raw_api_key_given != local.keys_vault_given
      error_message = "Supply the Datadog keys one way: either set datadog_api_key and datadog_app_key, or leave them empty and set datadog_keys_vault_id to a home-region vault holding DatadogAPIKey and DatadogAppKey secrets."
    }
    precondition {
      condition     = !(local.keys_vault_given && var.existing_home_region_vault_id != null && var.existing_home_region_vault_id != "")
      error_message = "datadog_keys_vault_id and existing_home_region_vault_id can't both be set. With datadog_keys_vault_id no Datadog vault is created, so there is nothing to reuse."
    }
    precondition {
      condition     = !(local.keys_from_vault && var.enable_regional_vaults)
      error_message = "enable_regional_vaults can't be used with datadog_keys_vault_id: copying the API key into each regional vault would save it in the Terraform state. Turn off enable_regional_vaults; every region's forwarders then read the key from the home-region vault."
    }
    precondition {
      condition     = !(local.keys_from_vault && data.external.check_resources_in_state.result.restapi_registration == "true")
      error_message = "This install registered the tenancy with datadog_api_key and datadog_app_key. Switching an existing install to datadog_keys_vault_id isn't supported. Keep setting both keys."
    }
    precondition {
      condition     = !(!local.keys_from_vault && data.external.check_resources_in_state.result.vault_registration == "true")
      error_message = "This install reads the Datadog keys from datadog_keys_vault_id. Switching an existing install back to datadog_api_key and datadog_app_key isn't supported. Keep datadog_keys_vault_id set and the keys empty."
    }
  }
}
