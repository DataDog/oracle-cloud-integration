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

  provisioner "local-exec" {
    command = "bash ${path.module}/register_tenancy.sh upsert"
    # The body carries the service user's private key, which makes it a
    # sensitive value; Terraform would then hide all of this provisioner's
    # output, including its error messages. Provisioner settings are neither
    # saved in the state nor shown in the plan, and the script never prints the
    # body, so it is passed as a non-sensitive value to keep the logs readable.
    environment = {
      DD_SITE           = var.datadog_site
      TENANCY_OCID      = var.tenancy_ocid
      API_KEY_SECRET_ID = var.api_key_secret_id
      APP_KEY_SECRET_ID = var.app_key_secret_id
      SECRETS_REGION    = var.home_region
      CLIENT_ID         = var.client_id
      REQUEST_BODY      = nonsensitive(local.request_data)
    }
  }
}

# Deletes the integration on destroy. Its inputs never change after creation, so
# it is only destroyed when the stack is destroyed (or leaves the vault flow).
# A destroy provisioner may only use self, so everything it needs is in input;
# none of it is secret.
resource "terraform_data" "vault_deregistration" {
  count = var.keys_from_vault ? 1 : 0

  input = {
    script            = "${path.module}/register_tenancy.sh"
    datadog_site      = var.datadog_site
    tenancy_ocid      = var.tenancy_ocid
    api_key_secret_id = var.api_key_secret_id
    app_key_secret_id = var.app_key_secret_id
    secrets_region    = var.home_region
    client_id         = var.client_id
  }

  provisioner "local-exec" {
    when    = destroy
    command = "bash ${self.input.script} delete"
    environment = {
      DD_SITE           = self.input.datadog_site
      TENANCY_OCID      = self.input.tenancy_ocid
      API_KEY_SECRET_ID = self.input.api_key_secret_id
      APP_KEY_SECRET_ID = self.input.app_key_secret_id
      SECRETS_REGION    = self.input.secrets_region
      CLIENT_ID         = self.input.client_id
    }
  }
}
