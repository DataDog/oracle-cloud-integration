#!/usr/bin/env bash
#
# Registers (upsert) or deregisters (delete) the OCI tenancy with Datadog when
# the Datadog API and application keys are read from an OCI Vault.
#
# The keys are fetched from the vault here, at run time, so they never become
# Terraform values: they are not in the Terraform state, the plan, the
# Terraform variables, or this command's arguments. They are handed to curl through its
# config on stdin (not argv), so they do not show up in the process list.
# Never echo a key or the request body: apply output is often kept in CI logs.
#
# Usage: register_tenancy.sh upsert|delete
#
# Environment:
#   DD_SITE            Datadog site, e.g. datadoghq.com
#   TENANCY_OCID       Tenancy OCID (the Datadog integration's id)
#   API_KEY_SECRET_ID  OCID of the DatadogAPIKey secret
#   APP_KEY_SECRET_ID  OCID of the DatadogAppKey secret
#   SECRETS_REGION     Region of the vault holding both secrets (home region)
#   CLIENT_ID          Value of the Client-ID header
#   REQUEST_BODY       JSON request body (upsert only)
#   OCI_CLI_PROFILE    (optional) OCI CLI config profile; the OCI CLI reads it
#                      directly

set -euo pipefail

ACTION="${1:-}"
if [ "$ACTION" != "upsert" ] && [ "$ACTION" != "delete" ]; then
  echo "usage: $0 upsert|delete" >&2
  exit 2
fi

for name in DD_SITE TENANCY_OCID API_KEY_SECRET_ID APP_KEY_SECRET_ID SECRETS_REGION CLIENT_ID; do
  if [ -z "${!name:-}" ]; then
    echo "ERROR: missing required environment variable $name" >&2
    exit 2
  fi
done
if [ "$ACTION" = "upsert" ] && [ -z "${REQUEST_BODY:-}" ]; then
  echo "ERROR: missing required environment variable REQUEST_BODY" >&2
  exit 2
fi

export OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING=True

WORK_DIR=$(mktemp -d)
chmod 700 "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT

# Prints the decoded content of a secret's current version. The caller keeps it
# in a variable; nothing here is written to stdout except the value itself.
read_secret() {
  local secret_id="$1" label="$2" content
  if ! content=$(oci secrets secret-bundle get \
    --secret-id "$secret_id" \
    --region "$SECRETS_REGION" \
    --query 'data."secret-bundle-content".content' \
    --raw-output 2>"$WORK_DIR/oci_err"); then
    echo "ERROR: could not read the $label secret ($secret_id) in $SECRETS_REGION:" >&2
    cat "$WORK_DIR/oci_err" >&2
    echo "The user running Terraform needs 'read secret-bundles' on that secret." >&2
    exit 1
  fi
  if [ -z "$content" ] || [ "$content" = "null" ]; then
    echo "ERROR: the $label secret ($secret_id) has no content." >&2
    exit 1
  fi
  # Secret bundles are always base64. Strip surrounding whitespace so a key
  # pasted with a trailing newline still works.
  printf '%s' "$content" | base64 --decode | tr -d '[:space:]'
}

DD_API_KEY=$(read_secret "$API_KEY_SECRET_ID" "DatadogAPIKey")
DD_APP_KEY=$(read_secret "$APP_KEY_SECRET_ID" "DatadogAppKey")
if [ -z "$DD_API_KEY" ] || [ -z "$DD_APP_KEY" ]; then
  echo "ERROR: DatadogAPIKey or DatadogAppKey decoded to an empty value." >&2
  exit 1
fi

BASE_URL="https://api.${DD_SITE}/api/v2/integration/oci/tenancies"
ITEM_URL="${BASE_URL}/${TENANCY_OCID}"

# Runs one request and prints the HTTP status code. The response body goes to
# $WORK_DIR/response so it can be shown on failure; the keys travel only in the
# curl config read from stdin.
dd_request() {
  local method="$1" url="$2" with_body="${3:-}"
  local -a extra=()
  # Retry only GET and DELETE. A retried POST whose first attempt landed but
  # whose response was lost would fail with 409 even though it worked.
  case "$method" in
    GET | DELETE) extra+=(--retry 3 --retry-delay 5) ;;
  esac
  if [ -n "$with_body" ]; then
    printf '%s' "$REQUEST_BODY" >"$WORK_DIR/body.json"
    extra+=(--data-binary "@$WORK_DIR/body.json")
  fi
  printf 'header = "DD-API-KEY: %s"\nheader = "DD-APPLICATION-KEY: %s"\n' "$DD_API_KEY" "$DD_APP_KEY" |
    curl --silent --show-error --config - \
      --request "$method" \
      --header "Content-Type: application/json" \
      --header "Client-ID: ${CLIENT_ID}" \
      --output "$WORK_DIR/response" \
      --write-out '%{http_code}' \
      ${extra[@]+"${extra[@]}"} \
      "$url"
}

fail_with_response() {
  local what="$1" status="$2"
  echo "ERROR: $what failed with HTTP $status:" >&2
  cat "$WORK_DIR/response" >&2 || true
  echo >&2
  exit 1
}

case "$ACTION" in
  upsert)
    status=$(dd_request GET "$ITEM_URL")
    case "$status" in
      200)
        status=$(dd_request PATCH "$ITEM_URL" body)
        [[ "$status" =~ ^2 ]] || fail_with_response "Updating the Datadog OCI integration" "$status"
        echo "✅ Updated the Datadog OCI integration for tenancy $TENANCY_OCID"
        ;;
      404)
        status=$(dd_request POST "$BASE_URL" body)
        [[ "$status" =~ ^2 ]] || fail_with_response "Creating the Datadog OCI integration" "$status"
        echo "✅ Created the Datadog OCI integration for tenancy $TENANCY_OCID"
        ;;
      *)
        fail_with_response "Looking up the Datadog OCI integration" "$status"
        ;;
    esac
    ;;
  delete)
    status=$(dd_request DELETE "$ITEM_URL")
    case "$status" in
      2*) echo "✅ Deleted the Datadog OCI integration for tenancy $TENANCY_OCID" ;;
      404) echo "The Datadog OCI integration for tenancy $TENANCY_OCID was already gone." ;;
      *) fail_with_response "Deleting the Datadog OCI integration" "$status" ;;
    esac
    ;;
esac
