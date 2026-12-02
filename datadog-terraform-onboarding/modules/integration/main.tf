terraform {
  required_version = ">= 1.5.0"
  required_providers {
    restapi = {
      source  = "Mastercard/restapi"
      version = ">= 1.20.0"
    }
    external = {
      source  = "hashicorp/external"
      version = ">= 2.0.0"
    }
  }
}

# Raw-key flow: the keys come from the stack variables and the restapi provider
# registers the tenancy, as before.
resource "restapi_object" "datadog_tenancy_integration" {
  count        = var.keys_from_vault ? 0 : 1
  path         = "/api/v2/integration/oci/tenancies"
  data         = local.request_data
  id_attribute = "data/id"
  read_path    = "/api/v2/integration/oci/tenancies/{id}"
}

# Installs from before keys_from_vault existed have this resource without an
# index. Without this block Terraform would delete their integration in
# Datadog and create it again.
moved {
  from = restapi_object.datadog_tenancy_integration
  to   = restapi_object.datadog_tenancy_integration[0]
}

# Vault flow: the keys live only in the customer's vault (DatadogAPIKey and
# DatadogAppKey). Terraform never reads their values, so they stay out of the
# state; register_tenancy.sh fetches them at run time with the OCI CLI and
# calls the Datadog API itself.
#
# Registration and deregistration are split into two resources so that a
# change to the request body re-runs only the upsert. A single resource with a
# destroy provisioner would delete the integration and create it again on every
# change.
resource "terraform_data" "vault_registration" {
  count = var.keys_from_vault ? 1 : 0

  # Re-run the upsert whenever the request body changes. Only the hash is saved.
  triggers_replace = sha256(local.request_data)

  lifecycle {
    precondition {
      condition     = var.app_key_secret_id != null
      error_message = "The vault holding the Datadog keys has no ACTIVE secret named DatadogAppKey. Create it with your Datadog application key as its content, or set datadog_api_key and datadog_app_key directly."
    }
  }

  provisioner "local-exec" {
    command = "bash ${path.module}/register_tenancy.sh upsert"
    # The body carries the service user's private key, which makes it a
    # sensitive value; Terraform would then hide all of this provisioner's
    # output, including its error messages. Provisioner settings are neither
    # saved in the state nor shown in the plan, and the script never prints the
    # body, so it is passed as a non-sensitive value to keep the logs readable.
    environment = merge(local.registration_env, { REQUEST_BODY = nonsensitive(local.request_data) })
  }
}

# Deletes the integration on destroy. Its inputs never change after creation, so
# it is only destroyed when the stack is destroyed (or leaves the vault flow).
# A destroy provisioner may only use self, so everything it needs is in input;
# none of it is secret.
resource "terraform_data" "vault_deregistration" {
  count = var.keys_from_vault ? 1 : 0

  input = merge(local.registration_env, { SCRIPT = "${path.module}/register_tenancy.sh" })

  provisioner "local-exec" {
    when        = destroy
    command     = "bash ${self.input.SCRIPT} delete"
    environment = self.input
  }
}
