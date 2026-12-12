from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path


MITMPROXY_DIR = Path(__file__).resolve().parents[1]
os.environ["WP3_SUBNET"] = "172.16.42.0/24"
sys.path.insert(0, str(MITMPROXY_DIR / "addons"))
sys.path.insert(0, str(MITMPROXY_DIR))

from wp3_profiles import (  # noqa: E402
    PROFILES,
    ProfileConfigError,
    ProfileRule,
    ProfileRules,
    parse_document,
    request_delay_seconds,
    response_delay_seconds,
)


class ProfileConfigTests(unittest.TestCase):
    def test_parses_and_normalizes_rules(self) -> None:
        rules = parse_document(
            {
                "version": 1,
                "rules": [
                    {
                        "client_ip": "172.16.42.124",
                        "host": "API.Example.COM.",
                        "profile": "slow",
                    }
                ],
            }
        )

        self.assertEqual(
            rules.rules,
            (
                ProfileRule(
                    client_ip="172.16.42.124",
                    host="api.example.com",
                    profile="slow",
                ),
            ),
        )

    def test_rejects_duplicate_client_and_host(self) -> None:
        with self.assertRaisesRegex(ProfileConfigError, "duplicate rule"):
            parse_document(
                {
                    "version": 1,
                    "rules": [
                        {
                            "client_ip": "172.16.42.124",
                            "host": "api.example.com",
                            "profile": "slow",
                        },
                        {
                            "client_ip": "172.16.42.124",
                            "host": "API.EXAMPLE.COM.",
                            "profile": "degraded",
                        },
                    ],
                }
            )

    def test_rejects_non_wp3_client(self) -> None:
        with self.assertRaisesRegex(ProfileConfigError, "inside 172.16.42.0/24"):
            parse_document(
                {
                    "version": 1,
                    "rules": [
                        {
                            "client_ip": "192.0.2.10",
                            "host": "api.example.com",
                            "profile": "slow",
                        }
                    ],
                }
            )

    def test_rejects_wildcard_host(self) -> None:
        with self.assertRaisesRegex(ProfileConfigError, "exact hostname"):
            parse_document(
                {
                    "version": 1,
                    "rules": [
                        {
                            "client_ip": "172.16.42.124",
                            "host": "*.example.com",
                            "profile": "slow",
                        }
                    ],
                }
            )

    def test_rejects_unknown_fields(self) -> None:
        with self.assertRaisesRegex(ProfileConfigError, "contain only"):
            parse_document(
                {
                    "version": 1,
                    "rules": [],
                    "enabled": True,
                }
            )


class ProfileMatchingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.rules = ProfileRules(
            rules=(
                ProfileRule(
                    client_ip="172.16.42.124",
                    host="api.example.com",
                    profile="degraded",
                ),
            )
        )

    def test_matches_exact_client_and_normalized_host(self) -> None:
        profile = self.rules.match("172.16.42.124", "API.Example.COM.")

        self.assertEqual(profile, PROFILES["degraded"])

    def test_does_not_match_other_client(self) -> None:
        self.assertIsNone(
            self.rules.match("172.16.42.125", "api.example.com")
        )

    def test_does_not_match_subdomain(self) -> None:
        self.assertIsNone(
            self.rules.match("172.16.42.124", "cdn.api.example.com")
        )


class ProfileTimingTests(unittest.TestCase):
    def test_slow_request_delay_includes_latency_and_upload(self) -> None:
        self.assertAlmostEqual(
            request_delay_seconds(PROFILES["slow"], 32_000),
            2.0,
        )

    def test_slow_response_delay_uses_download_rate(self) -> None:
        self.assertAlmostEqual(
            response_delay_seconds(PROFILES["slow"], 64_000),
            1.0,
        )

    def test_regular_profile_adds_no_delay(self) -> None:
        self.assertEqual(
            request_delay_seconds(PROFILES["regular"], 10_000_000),
            0.0,
        )
        self.assertEqual(
            response_delay_seconds(PROFILES["regular"], 10_000_000),
            0.0,
        )


if __name__ == "__main__":
    unittest.main()
