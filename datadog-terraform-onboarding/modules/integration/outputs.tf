output "api_output" {
  value = {
    # No response is kept in the vault flow: register_tenancy.sh prints it.
    response = one(restapi_object.datadog_tenancy_integration[*].api_response)
  }
}
