#*************************************
#   Where the Datadog keys come from
#*************************************
#
# Three supported combinations:
#   1. Raw keys, no vault: the stack creates datadog-vault and stores the API
#      key in it; the restapi provider registers the tenancy. (Default.)
#   2. Raw keys and existing_home_region_vault_id: the forwarders read the
#      DatadogAPIKey already in that vault (recovering a previous install);
#      the raw keys register the tenancy. (Unchanged legacy behavior.)
#   3. existing_home_region_vault_id and no raw keys ("vault flow"): both keys
#      are read from that vault, from the DatadogAPIKey and DatadogAppKey
#      secrets. Terraform only looks up the secrets' OCIDs, never their
#      content, so no key value is saved in the state. register_tenancy.sh
#      fetches the values at run time to register the tenancy.
#
# Keep in sync with datadog-terraform-onboarding/key_source.tf.

locals {
  use_existing_vault = var.existing_home_region_vault_id != null && var.existing_home_region_vault_id != ""
  raw_api_key_given  = var.datadog_api_key != null && var.datadog_api_key != ""
  raw_app_key_given  = var.datadog_app_key != null && var.datadog_app_key != ""
  keys_from_vault    = local.use_existing_vault && !local.raw_api_key_given && !local.raw_app_key_given

  # OCID of the ACTIVE DatadogAppKey secret (vault flow only). The API key's
  # secret is looked up by module.kms, which hands it to the forwarders too.
  app_key_secret_id = local.keys_from_vault && local.is_current_region_home_region ? try(
    [for s in data.oci_vault_secrets.datadog_app_key[0].secrets : s.id if s.state == "ACTIVE"][0],
    null
  ) : null
}

data "oci_kms_vault" "datadog_keys" {
  count    = local.keys_from_vault && local.is_current_region_home_region ? 1 : 0
  vault_id = var.existing_home_region_vault_id
}

# Metadata only (OCID, name, state); the secret's content is never read here.
data "oci_vault_secrets" "datadog_app_key" {
  count          = local.keys_from_vault && local.is_current_region_home_region ? 1 : 0
  compartment_id = data.oci_kms_vault.datadog_keys[0].compartment_id
  vault_id       = data.oci_kms_vault.datadog_keys[0].id
  name           = "DatadogAppKey"
}

# Which registration resource an earlier apply created. Switching an existing
# install between the restapi registration and the vault registration is not
# supported yet: Terraform could run the old resource's delete after the new
# one's create and leave the tenancy unregistered in Datadog.
data "external" "registration_in_state" {
  program = ["bash", "-c", <<-EOT
    STATE=$(terraform state list 2>/dev/null)
    RESTAPI="false"
    VAULT="false"
    echo "$STATE" | grep -q 'restapi_object\.datadog_tenancy_integration' && RESTAPI="true"
    echo "$STATE" | grep -q 'terraform_data\.vault_registration' && VAULT="true"
    echo "{\"restapi\": \"$RESTAPI\", \"vault\": \"$VAULT\"}"
  EOT
  ]
}

resource "terraform_data" "datadog_key_source_validation" {
  lifecycle {
    precondition {
      condition     = local.raw_api_key_given == local.raw_app_key_given
      error_message = "Set both datadog_api_key and datadog_app_key, or neither. To read both keys from a vault instead, leave both empty and set existing_home_region_vault_id."
    }
    precondition {
      condition     = local.raw_api_key_given || local.use_existing_vault
      error_message = "No Datadog keys were given. Either set datadog_api_key and datadog_app_key, or set existing_home_region_vault_id to a vault in the home region that holds DatadogAPIKey and DatadogAppKey secrets."
    }
    precondition {
      condition     = !(local.keys_from_vault && var.enable_regional_vaults)
      error_message = "enable_regional_vaults can't be used when the Datadog keys are read from a vault: copying the API key into each regional vault would save it in the Terraform state. Turn off enable_regional_vaults; every region's forwarders then read the key from the home-region vault."
    }
    precondition {
      condition     = !local.keys_from_vault || !local.is_current_region_home_region || local.app_key_secret_id != null
      error_message = "The vault ${coalesce(var.existing_home_region_vault_id, "-")} has no ACTIVE secret named DatadogAppKey. Create it with your Datadog application key as its content, or set datadog_api_key and datadog_app_key directly."
    }
    precondition {
      condition     = !(local.keys_from_vault && data.external.registration_in_state.result.restapi == "true")
      error_message = "This stack registered the tenancy with datadog_api_key and datadog_app_key. Switching an existing install to reading the keys from a vault isn't supported yet. Keep setting both keys."
    }
    precondition {
      condition     = !(!local.keys_from_vault && data.external.registration_in_state.result.vault == "true")
      error_message = "This stack reads the Datadog keys from the vault in existing_home_region_vault_id. Switching an existing install back to datadog_api_key and datadog_app_key isn't supported yet. Leave both keys empty."
    }
  }
}
