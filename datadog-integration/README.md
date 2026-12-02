# Purpose

This folder defines the OCI stack used to install the datadog OCI integration via Quickstart

## Reading the Datadog keys from an OCI Vault

By default the Datadog API key and application key are entered as stack form. To keep them out of the stack form and the Terraform state, store them in a vault instead:

1. In the **home region**, create or pick a vault (any name, any compartment).
2. Add two secrets to it, with your keys as plain-text content:
   - `DatadogAPIKey`: your Datadog API key
   - `DatadogAppKey`: your Datadog application key
3. Leave **Datadog API Key** and **Datadog Application Key** empty, and set **Vault with Datadog Keys (OCID)** (`existing_home_region_vault_id`) to that vault.
4. Keep `enable_regional_vaults` off. Every region's forwarders read the API key from this vault.

The user running the stack needs `read secret-bundles` on both secrets. The stack grants the forwarder functions read access to this vault.

Terraform only looks up the two secrets' OCIDs. The forwarders read `DatadogAPIKey` when they run, and `modules/integration/register_tenancy.sh` reads both secrets when it registers the tenancy with Datadog (or removes it on destroy). To rotate a key, add a new version of its secret. Moving an existing install between typed keys and the vault isn't supported yet.
