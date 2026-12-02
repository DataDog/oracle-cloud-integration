output "api_output" {
  value = {
    # Only the raw-key flow (restapi_object) returns the API response.
    response = one(restapi_object.datadog_tenancy_integration[*].api_response)
  }
}
