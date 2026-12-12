from __future__ import annotations

import importlib.util
import os
import sys
import types
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, Mock


MITMPROXY_DIR = Path(__file__).resolve().parents[1]
ADDON_DIR = MITMPROXY_DIR / "addons"
os.environ["WP3_SUBNET"] = "172.16.42.0/24"
sys.path.insert(0, str(ADDON_DIR))

fake_mitmproxy = types.ModuleType("mitmproxy")
fake_mitmproxy.ctx = types.SimpleNamespace(
    log=types.SimpleNamespace(info=Mock(), error=Mock()),
    options=types.SimpleNamespace(wp3_throttle_rules=""),
)
fake_mitmproxy.exceptions = types.SimpleNamespace(
    OptionsError=type("OptionsError", (Exception,), {})
)
fake_mitmproxy.http = types.SimpleNamespace(HTTPFlow=object)
sys.modules.setdefault("mitmproxy", fake_mitmproxy)

spec = importlib.util.spec_from_file_location(
    "wp3_throttle_under_test",
    ADDON_DIR / "wp3_throttle.py",
)
assert spec is not None
assert spec.loader is not None
wp3_throttle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wp3_throttle)

from wp3_profiles import ProfileRule, ProfileRules  # noqa: E402


def make_flow(
    *,
    client_ip: str = "172.16.42.124",
    host: str = "api.example.com",
    request_size: int = 0,
    response_size: int = 0,
) -> types.SimpleNamespace:
    return types.SimpleNamespace(
        client_conn=types.SimpleNamespace(peername=(client_ip, 50000)),
        request=types.SimpleNamespace(
            pretty_host=host,
            raw_content=b"x" * request_size,
        ),
        response=types.SimpleNamespace(raw_content=b"x" * response_size),
        metadata={},
        kill=Mock(),
    )


class ThrottleHookTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self.addon = wp3_throttle.WP3Throttle()
        self.addon._rules = ProfileRules(
            rules=(
                ProfileRule(
                    client_ip="172.16.42.124",
                    host="api.example.com",
                    profile="slow",
                ),
            )
        )
        self.addon._reload_if_changed = Mock()

    async def test_request_applies_latency_and_upload_delay(self) -> None:
        flow = make_flow(request_size=32_000)
        wp3_throttle.asyncio.sleep = AsyncMock()

        await self.addon.request(flow)

        self.assertEqual(flow.metadata["wp3_throttle_profile"], "slow")
        wp3_throttle.asyncio.sleep.assert_awaited_once_with(2.0)
        flow.kill.assert_not_called()

    async def test_response_applies_download_delay(self) -> None:
        flow = make_flow(response_size=64_000)
        flow.metadata["wp3_throttle_profile"] = "slow"
        wp3_throttle.asyncio.sleep = AsyncMock()

        await self.addon.response(flow)

        wp3_throttle.asyncio.sleep.assert_awaited_once_with(1.0)

    async def test_other_client_is_not_throttled(self) -> None:
        flow = make_flow(client_ip="172.16.42.125", request_size=32_000)
        wp3_throttle.asyncio.sleep = AsyncMock()

        await self.addon.request(flow)

        wp3_throttle.asyncio.sleep.assert_not_awaited()
        self.assertNotIn("wp3_throttle_profile", flow.metadata)

    async def test_offline_profile_kills_matching_flow(self) -> None:
        self.addon._rules = ProfileRules(
            rules=(
                ProfileRule(
                    client_ip="172.16.42.124",
                    host="api.example.com",
                    profile="offline",
                ),
            )
        )
        flow = make_flow()

        await self.addon.request(flow)

        flow.kill.assert_called_once_with()


if __name__ == "__main__":
    unittest.main()
