mock_provider "oci" {}
mock_provider "null" {}

variables {
  tenancy_id       = "ocid1.tenancy.oc1..example"
  compartment_id   = "ocid1.compartment.oc1..example"
  current_user_id  = "ocid1.user.oc1..example"
  idcs_endpoint    = "https://example.invalid"
  user_name        = "datadog-test"
  user_group_name  = "datadog-test"
  user_policy_name = "datadog-test-user-policy"
  dg_policy_name   = "datadog-test-dynamic-policy"
  dg_sch_name      = "datadog-test-connector"
  dg_fn_name       = "datadog-test-function"
}

run "integration_policy_statement_limit" {
  command = plan

  module {
    source = "../../datadog-integration/modules/auth"
  }

  assert {
    condition     = length(oci_identity_policy.dd_auth.statements) == 11
    error_message = "The existing Datadog user policy must retain its 11 fixed statements."
  }

  assert {
    condition = alltrue([
      for policy in oci_identity_policy.object_storage_lifecycle :
      length(policy.statements) > 0 && length(policy.statements) <= 50 && policy.compartment_id == var.tenancy_id
    ])
    error_message = "Each lifecycle policy must be tenancy-attached and contain 1 to 50 statements."
  }

  assert {
    condition = sort(flatten(oci_identity_policy.object_storage_lifecycle[*].statements)) == sort([
      for region in toset(var.subscribed_regions) :
      "Allow service objectstorage-${region} to manage object-family in compartment id ${var.compartment_id} where target.bucket.name=/dd-*/"
    ])
    error_message = "Each subscribed region must retain exactly one lifecycle grant with its original scope."
  }
}

run "onboarding_policy_statement_limit" {
  command = plan

  module {
    source = "../../datadog-terraform-onboarding/modules/auth"
  }

  assert {
    condition     = length(oci_identity_policy.dd_auth.statements) == 11
    error_message = "The existing Datadog user policy must retain its 11 fixed statements."
  }

  assert {
    condition = alltrue([
      for policy in oci_identity_policy.object_storage_lifecycle :
      length(policy.statements) > 0 && length(policy.statements) <= 50 && policy.compartment_id == var.tenancy_id
    ])
    error_message = "Each lifecycle policy must be tenancy-attached and contain 1 to 50 statements."
  }

  assert {
    condition = sort(flatten(oci_identity_policy.object_storage_lifecycle[*].statements)) == sort([
      for region in toset(var.subscribed_regions) :
      "Allow service objectstorage-${region} to manage object-family in compartment id ${var.compartment_id} where target.bucket.name=/dd-*/"
    ])
    error_message = "Each subscribed region must retain exactly one lifecycle grant with its original scope."
  }
}
