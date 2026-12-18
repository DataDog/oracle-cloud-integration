#!/usr/bin/env python3
"""OCI -> Datadog Custom OIDC WIF / WIF-I credential exchange helper.

Implements the OCI Identity Domain principal token-exchange flow:
  1. Uses OCI InstancePrincipalsDelegationTokenSigner (Resource Manager) or
     InstancePrincipalsSecurityTokenSigner (Compute / Function) to sign a POST
     to `{oci_identity_domain_url}/oauth2/v1/token` with:
       grant_type=urn:ietf:params:oauth:grant-type:token-exchange
       requested_token_type=urn:ietf:params:oauth:token-type:access_token
       scope=urn:opc:idm:__myscopes__
       custom_claims=dd_org_uuid
  2. Exchanges the Oracle-signed JWT (`Authorization: Delegated oidc-<jwt>`)
     with Datadog for:
       - POST /api/v2/delegated-token (15m Bearer JWT for /api/v2/integration/oci/tenancies)
       - POST /api/v2/intake-key      (managed-rotation API key for intake/Vault seeding)

Note: For Terraform, remember that `data "external"` values are persisted in
Terraform state. Keep state encrypted/restricted, and prefer runtime exchange
inside long-running OCI forwarder workloads where possible.
"""

import argparse
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

WIF_SITES = frozenset({
    "datadoghq.com",
    "datadoghq.eu",
    "us3.datadoghq.com",
    "us5.datadoghq.com",
    "ap1.datadoghq.com",
    "ap2.datadoghq.com",
    "uk1.datadoghq.com",
    "datad0g.com",
})


class OciWifError(RuntimeError):
    """Sanitized error that never includes tokens, keys, or signed headers."""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def _validate_site(site):
    if site not in WIF_SITES:
        raise OciWifError(f"Unsupported Datadog site for WIF: {site}")
    return site


def _validate_domain_url(domain_url):
    parsed = urllib.parse.urlparse(domain_url.rstrip("/"))
    if parsed.scheme != "https" or not parsed.netloc:
        raise OciWifError("oci_identity_domain_url must be an HTTPS URL")
    return domain_url.rstrip("/")


def fetch_oracle_jwt(domain_url, signer=None, custom_claims="dd_org_uuid"):
    """Exchange OCI workload/delegation principal for an Oracle-signed OIDC access JWT."""
    domain = _validate_domain_url(domain_url)
    if signer is None:
        import oci

        delegation_file = os.environ.get("OCI_DELEGATION_TOKEN_FILE", "").strip()
        if delegation_file and os.path.exists(delegation_file):
            with open(delegation_file, "r", encoding="utf-8") as fh:
                delegation_token = fh.read().strip()
            signer = oci.auth.signers.InstancePrincipalsDelegationTokenSigner(
                delegation_token=delegation_token
            )
        else:
            signer = oci.auth.signers.InstancePrincipalsSecurityTokenSigner()

    import requests

    form = {
        "grant_type": "urn:ietf:params:oauth:grant-type:token-exchange",
        "requested_token_type": "urn:ietf:params:oauth:token-type:access_token",
        "scope": "urn:opc:idm:__myscopes__",
        "custom_claims": custom_claims,
    }
    resp = requests.post(
        f"{domain}/oauth2/v1/token",
        data=form,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        auth=signer,
        timeout=15,
        allow_redirects=False,
    )
    if not resp.ok:
        raise OciWifError(f"OCI Identity Domain token exchange failed (HTTP {resp.status_code})")
    jwt = (resp.json().get("access_token") or "").strip()
    if not jwt or jwt.count(".") != 2:
        raise OciWifError("OCI Identity Domain returned an invalid access token")
    return jwt


def exchange_datadog(site, oracle_jwt, kind):
    site = _validate_site(site)
    path = "/api/v2/intake-key" if kind == "intake-key" else "/api/v2/delegated-token"
    req = urllib.request.Request(
        f"https://api.{site}{path}",
        data=b"",
        method="POST",
        headers={
            "Authorization": f"Delegated oidc-{oracle_jwt}",
            "Accept": "application/vnd.api+json",
            "Dd-Call-Source": "oci-orm-wif",
        },
    )
    try:
        with urllib.request.build_opener(_NoRedirect()).open(req, timeout=15) as r:
            payload = json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as err:
        raise OciWifError(f"Datadog rejected OCI WIF {kind} exchange (HTTP {err.code})") from None
    except (OSError, urllib.error.URLError, ValueError):
        raise OciWifError(f"Failed to reach Datadog WIF {kind} endpoint") from None

    attrs = payload.get("data", {}).get("attributes", {})
    if kind == "intake-key":
        key = (attrs.get("api_key") or "").strip()
        if not key:
            raise OciWifError("Datadog returned empty api_key")
        return key
    token = (attrs.get("access_token") or "").strip()
    if not token:
        raise OciWifError("Datadog returned empty access_token")
    return token


def run_terraform_external(query):
    site = query["datadog_site"]
    domain_url = query["oci_identity_domain_url"]
    include_intake = str(query.get("include_intake_key", "true")).lower() == "true"
    oracle_jwt = fetch_oracle_jwt(domain_url)
    access_token = exchange_datadog(site, oracle_jwt, "delegated-token")
    out = {"access_token": access_token}
    if include_intake:
        out["api_key"] = exchange_datadog(site, oracle_jwt, "intake-key")
    return out


def main(argv=None):
    p = argparse.ArgumentParser(description="OCI -> Datadog Custom OIDC WIF exchange")
    p.add_argument("--terraform-external", action="store_true")
    p.add_argument("--site", default=os.environ.get("DD_SITE", "datadoghq.com"))
    p.add_argument("--domain-url", default=os.environ.get("OCI_IDENTITY_DOMAIN_URL", ""))
    p.add_argument("--mode", choices=("delegated-token", "intake-key"), default="delegated-token")
    args = p.parse_args(argv)

    try:
        if args.terraform_external:
            query = json.loads(sys.stdin.read() or "{}")
            sys.stdout.write(json.dumps(run_terraform_external(query)))
            return 0
        oracle_jwt = fetch_oracle_jwt(args.domain_url)
        sys.stdout.write(exchange_datadog(args.site, oracle_jwt, args.mode))
        return 0
    except OciWifError as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
