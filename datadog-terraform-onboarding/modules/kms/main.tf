terraform {
  required_version = ">= 1.5.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 8.1"
    }
    null = {
      source  = "hashicorp/null"
      version = ">= 3.0"
    }
  }
}

locals {
  # When the customer reuses an existing vault (a prior datadog-vault being
  # recovered, or the customer's own vault holding the Datadog keys), we read
  # the vault and its secrets via data sources instead of creating them. The
  # DatadogAPIKey secret is reused as-is — we do NOT create a new one — because
  # OCI holds a secret name for the entire pending-deletion window (~30 days),
  # so a fresh secret of the same name would be rejected as a duplicate. Nothing
  # is written to a reused vault, so neither its name nor its keys matter.
  reuse_vault = var.existing_home_region_vault_id != null && var.existing_home_region_vault_id != ""
}

# Reuse path: read the existing vault by OCID.
data "oci_kms_vault" "existing" {
  count    = local.reuse_vault ? 1 : 0
  vault_id = var.existing_home_region_vault_id
}

# Reuse path: list the vault's secrets once (metadata only, never their
# content) and pick DatadogAPIKey and DatadogAppKey below. compartment_id is
# taken from the reused vault rather than var.compartment_id, matching the
# precheck's validate_existing_vault, so a vault in another compartment works.
data "oci_vault_secrets" "existing" {
  count          = local.reuse_vault ? 1 : 0
  compartment_id = data.oci_kms_vault.existing[0].compartment_id
  vault_id       = data.oci_kms_vault.existing[0].id
}

locals {
  # Resolve the vault OCID from whichever path is active.
  vault_id = local.reuse_vault ? data.oci_kms_vault.existing[0].id : oci_kms_vault.datadog_vault[0].id
  key_id   = local.reuse_vault ? null : oci_kms_key.datadog_key[0].id
  # OCID of the ACTIVE secret with each name in the reused vault, or null.
  # try() keeps an empty filtered list from throwing at plan time; the
  # validation provisioner below (and the callers' checks) give a clear message.
  existing_secret_ids = {
    for name in ["DatadogAPIKey", "DatadogAppKey"] : name => local.reuse_vault ? try(
      [for s in data.oci_vault_secrets.existing[0].secrets : s.id if s.secret_name == name && s.state == "ACTIVE"][0],
      null
    ) : null
  }
  existing_secret_id = local.existing_secret_ids["DatadogAPIKey"]
}

# Validate that the reused vault is usable before we rely on it: the vault must
# be ACTIVE AND contain an ACTIVE DatadogAPIKey secret. Fails the apply early
# with a clear message instead of a downstream index-out-of-bounds or a failed
# forwarder.
resource "null_resource" "existing_vault_validation" {
  count = local.reuse_vault ? 1 : 0

  provisioner "local-exec" {
    when       = create
    on_failure = fail
    command    = <<-EOT
      VAULT_STATE='${data.oci_kms_vault.existing[0].state}'
      if [ "$VAULT_STATE" != "ACTIVE" ]; then
        echo "ERROR: existing_home_region_vault_id '${var.existing_home_region_vault_id}' is in state '$VAULT_STATE', not ACTIVE."
        echo "Cancel the deletion of the vault to restore it to ACTIVE, then re-apply."
        exit 1
      fi
      SECRET_ID='${local.existing_secret_id == null ? "" : local.existing_secret_id}'
      if [ -z "$SECRET_ID" ]; then
        echo "ERROR: existing_home_region_vault_id '${var.existing_home_region_vault_id}' was reused, but no ACTIVE secret named 'DatadogAPIKey' was found inside it."
        echo "Create it with your Datadog API key as its content, or cancel the deletion of the existing DatadogAPIKey secret to restore it to ACTIVE, then re-apply."
        exit 1
      fi
      echo "✅ Reusing existing vault ${var.existing_home_region_vault_id} and DatadogAPIKey secret $SECRET_ID"
    EOT
  }
}

# Create path: only when not reusing.
resource "oci_kms_vault" "datadog_vault" {
  count          = local.reuse_vault ? 0 : 1
  compartment_id = var.compartment_id
  display_name   = "datadog-vault"
  vault_type     = "DEFAULT"
  freeform_tags  = var.tags
  defined_tags   = var.defined_tags

  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
}

# Workaround for OCI provider race condition: vault DNS endpoint is not immediately
# resolvable after creation, causing key creation to fail.
resource "null_resource" "wait_for_vault_dns" {
  count      = local.reuse_vault ? 0 : 1
  depends_on = [oci_kms_vault.datadog_vault]
  triggers   = { vault_id = oci_kms_vault.datadog_vault[0].id }

  provisioner "local-exec" {
    command = <<-EOT
      export OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING=True
      for i in $(seq 1 30); do
        RESULT=$(timeout 15 oci kms management key list \
          --endpoint "${oci_kms_vault.datadog_vault[0].management_endpoint}" \
          --compartment-id "${var.compartment_id}" 2>&1)
        EXIT_CODE=$?
        if [ $EXIT_CODE -eq 0 ] || echo "$RESULT" | grep -q "ServiceError"; then exit 0; fi
        echo "Attempt $i: vault endpoint not yet reachable, retrying in 10s..."
        sleep 10
      done
      echo "ERROR: Vault endpoint did not become reachable after 300s. Re-apply the stack to retry."
      exit 1
    EOT
  }
}

resource "oci_kms_key" "datadog_key" {
  count          = local.reuse_vault ? 0 : 1
  compartment_id = var.compartment_id
  display_name   = "datadog-key"
  key_shape {
    algorithm = "AES"
    length    = 32
  }
  management_endpoint = oci_kms_vault.datadog_vault[0].management_endpoint
  freeform_tags       = var.tags
  defined_tags        = var.defined_tags
  depends_on          = [null_resource.wait_for_vault_dns]

  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
}

# The secret is created ONLY on the create path (fresh vault). On the reuse
# path the existing ACTIVE DatadogAPIKey secret is reused as-is — we do not
# create a new one, because OCI holds the secret name for the full pending-
# deletion window and a duplicate would be rejected. The reused secret's stored
# content is the API key the forwarder reads; the datadog_api_key variable is
# only written on the create path. To rotate the API key on a reused vault, the
# customer must update the secret content out-of-band or unset
# existing_home_region_vault_id to recreate the vault stack.
resource "oci_vault_secret" "api_key" {
  count          = local.reuse_vault ? 0 : 1
  compartment_id = var.compartment_id
  vault_id       = local.vault_id
  key_id         = local.key_id
  secret_name    = "DatadogAPIKey"
  secret_content {
    content_type = "BASE64"
    content      = base64encode(var.datadog_api_key)
  }
  freeform_tags = var.tags
  defined_tags  = var.defined_tags

  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
}
