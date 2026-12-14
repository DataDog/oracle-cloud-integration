# Purpose

This folder contains the terraform needed for the DataDog OCI Integration Terraform-only installation

## Reading the Datadog keys from an OCI Vault

By default the Datadog API key and application key are passed as `datadog_api_key` and `datadog_app_key`, and they end up in the Terraform state. To keep them out of the Terraform variables, plan and state, keep them in a vault instead:

1. In the **home region**, create or pick a vault (any name, any compartment).
2. In that vault, and in the vault's own compartment, create two secrets with your keys as plain-text content:
   - `DatadogAPIKey`: your Datadog API key
   - `DatadogAppKey`: your Datadog application key
3. Leave `datadog_api_key` and `datadog_app_key` unset, and set `existing_home_region_vault_id` to the vault's OCID. Leaving the keys out is what selects this flow; with the keys set, `existing_home_region_vault_id` keeps its other meaning (reusing a previous install's `datadog-vault`).
4. Keep `enable_regional_vaults` off. Every region's forwarders read the API key from this vault.

The OCI CLI must be installed and configured (it already is for the rest of this module), using the profile in `config_file_profile`. The user running Terraform needs:

- `read vaults` and `read secrets` (metadata) on the vault's compartment, to look up the two secrets' OCIDs
- `read secret-bundles` on both secrets, to read their content when the tenancy is registered or removed

The stack grants the forwarder functions `read secret-bundles` on the `DatadogAPIKey` secret only.

Terraform never reads the keys. The forwarders read `DatadogAPIKey` when they run, and `modules/integration/register_tenancy.sh` reads both secrets at apply time to register the tenancy with Datadog, or to remove it on destroy. The keys are passed to `curl` on standard input, never as arguments, and are never printed. To rotate a key, add a new version of its secret. An existing install can't switch between the two ways of supplying the keys.

Destroying a vault-flow install also reads both secrets, to remove the tenancy from Datadog. Run `terraform destroy` before deleting the vault or its secrets, and while the keys in them are still valid; otherwise the tenancy stays registered in Datadog. The removal runs the copy of `register_tenancy.sh` recorded at the last apply, so if you rename or move the `module` block that calls this module, run `terraform apply` once before destroying.
