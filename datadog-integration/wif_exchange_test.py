import io
import json
import unittest
import urllib.error
from unittest import mock

import wif_exchange as oci_wif


class _FakeResp:
    def __init__(self, payload):
        self._raw = json.dumps(payload).encode("utf-8")

    def read(self):
        return self._raw

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class OciWifExchangeTests(unittest.TestCase):
    def test_exchange_datadog_delegated_token_and_intake_key(self):
        seen = []

        def fake_open(req, timeout=15):
            seen.append((req.full_url, req.get_header("Authorization")))
            if req.full_url.endswith("/api/v2/delegated-token"):
                return _FakeResp({"data": {"attributes": {"access_token": "dd-jwt-123"}}})
            return _FakeResp({"data": {"attributes": {"api_key": "a" * 32}}})

        opener = mock.Mock(open=fake_open)
        with mock.patch("urllib.request.build_opener", return_value=opener):
            tok = oci_wif.exchange_datadog("datadoghq.com", "hdr.pay.sig", "delegated-token")
            key = oci_wif.exchange_datadog("datadoghq.com", "hdr.pay.sig", "intake-key")

        self.assertEqual(tok, "dd-jwt-123")
        self.assertEqual(key, "a" * 32)
        self.assertEqual(seen[0], ("https://api.datadoghq.com/api/v2/delegated-token", "Delegated oidc-hdr.pay.sig"))
        self.assertEqual(seen[1], ("https://api.datadoghq.com/api/v2/intake-key", "Delegated oidc-hdr.pay.sig"))

    def test_terraform_external_combines_delegated_token_and_intake_key(self):
        with (
            mock.patch.object(oci_wif, "fetch_oracle_jwt", return_value="h.p.s"),
            mock.patch.object(oci_wif, "exchange_datadog", side_effect=["dd-jwt", "k" * 32]),
        ):
            res = oci_wif.run_terraform_external({
                "datadog_site": "datadoghq.com",
                "oci_identity_domain_url": "https://idcs-example.identity.oraclecloud.com",
                "include_intake_key": "true",
            })
        self.assertEqual(res, {"access_token": "dd-jwt", "api_key": "k" * 32})

    def test_rejects_bad_site_and_sanitizes_http_error(self):
        with self.assertRaises(oci_wif.OciWifError):
            oci_wif.exchange_datadog("evil.example.com", "h.p.s", "delegated-token")

        opener = mock.Mock()
        opener.open.side_effect = urllib.error.HTTPError(
            "https://api.datadoghq.com/api/v2/delegated-token", 401, "Unauthorized", {}, io.BytesIO(b"secret-err")
        )
        with mock.patch("urllib.request.build_opener", return_value=opener):
            with self.assertRaises(oci_wif.OciWifError) as ctx:
                oci_wif.exchange_datadog("datadoghq.com", "h.p.s", "delegated-token")
        self.assertIn("HTTP 401", str(ctx.exception))
        self.assertNotIn("secret-err", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
