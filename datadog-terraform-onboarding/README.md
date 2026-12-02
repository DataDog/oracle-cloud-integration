# Purpose

This folder contains the terraform needed for the DataDog OCI Integration Terraform-only installation

## Reading the Datadog keys from an OCI Vault

By default the Datadog API key and application key are entered as Terraform variables. To keep them out of the Terraform variables and the Terraform state, store them in a vault instead:

1. In the **home region**, create or pick a vault (any name, any compartment).
2. Add two secrets to it, with your keys as plain-text content:
   - `DatadogAPIKey`: your Datadog API key
   - `DatadogAppKey`: your Datadog application key
3. Leave `datadog_api_key` and `datadog_app_key` unset, and set `existing_home_region_vault_id` to that vault. The OCI CLI must be installed and configured, as for the rest of this module.
4. Keep `enable_regional_vaults` off. Every region's forwarders read the API key from this vault.

The user running Terraform needs `read secret-bundles` on both secrets. The stack grants the forwarder functions read access to this vault.

Terraform only looks up the two secrets' OCIDs. The forwarders read `DatadogAPIKey` when they run, and `modules/integration/register_tenancy.sh` reads both secrets when it registers the tenancy with Datadog (or removes it on destroy). To rotate a key, add a new version of its secret. Moving an existing install between typed keys and the vault isn't supported yet.
