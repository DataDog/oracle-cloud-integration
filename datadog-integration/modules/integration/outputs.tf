output "api_output" {
  value = {
    # Only the raw-key flow (restapi_object) returns the API response.
    response = one(restapi_object.datadog_tenancy_integration[*].api_response)
  }
}

output "stack_id_from_job" {
  value = data.external.stack_info.result
}
