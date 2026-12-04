from __future__ import annotations

import asyncio
import os
import sys
from pathlib import Path
from typing import Any

from mitmproxy import ctx, exceptions, http

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

from wp3_profiles import (
    PROFILES,
    ProfileConfigError,
    ProfileRules,
    load_rules,
    request_delay_seconds,
    response_delay_seconds,
)


PROFILE_KEY = "wp3_throttle_profile"


class WP3Throttle:
    def __init__(self) -> None:
        self._rules_path: Path | None = None
        self._rules: ProfileRules | None = None
        self._accepted_signature: tuple[int, int] | None = None
        self._rejected_signature: tuple[int, int] | None = None

    def load(self, loader: Any) -> None:
        loader.add_option(
            name="wp3_throttle_rules",
            typespec=str,
            default="",
            help="Absolute path to the WP3 throttle profile rules JSON file.",
        )

    def configure(self, updated: set[str]) -> None:
        if "wp3_throttle_rules" not in updated:
            return

        rules_path = Path(ctx.options.wp3_throttle_rules)
        if not rules_path.is_absolute():
            raise exceptions.OptionsError(
                "wp3_throttle_rules must be an absolute path"
            )
        if not rules_path.is_file():
            raise exceptions.OptionsError(
                f"wp3_throttle_rules does not exist: {rules_path}"
            )
        if not os.access(rules_path, os.R_OK):
            raise exceptions.OptionsError(
                f"wp3_throttle_rules is not readable: {rules_path}"
            )

        try:
            rules = load_rules(rules_path)
            signature = self._signature(rules_path)
        except (OSError, ProfileConfigError) as exc:
            raise exceptions.OptionsError(
                f"invalid wp3_throttle_rules: {exc}"
            ) from exc

        self._rules_path = rules_path
        self._rules = rules
        self._accepted_signature = signature
        self._rejected_signature = None

    async def request(self, flow: http.HTTPFlow) -> None:
        self._reload_if_changed()
        if self._rules is None:
            return

        client_address = flow.client_conn.peername
        client_ip = client_address[0] if client_address else ""
        profile = self._rules.match(client_ip, flow.request.pretty_host)
        if profile is None or profile.name == "regular":
            return

        flow.metadata[PROFILE_KEY] = profile.name
        if profile.offline:
            ctx.log.info(
                "WP3 throttle profile offline terminated "
                f"{client_ip} -> {flow.request.pretty_host}"
            )
            flow.kill()
            return

        request_body = flow.request.raw_content or b""
        delay = request_delay_seconds(profile, len(request_body))
        if delay > 0:
            await asyncio.sleep(delay)

    async def response(self, flow: http.HTTPFlow) -> None:
        profile_name = flow.metadata.get(PROFILE_KEY)
        if not isinstance(profile_name, str):
            return

        profile = PROFILES.get(profile_name)
        if profile is None or profile.offline or flow.response is None:
            return

        response_body = flow.response.raw_content or b""
        delay = response_delay_seconds(profile, len(response_body))
        if delay > 0:
            await asyncio.sleep(delay)

    def _reload_if_changed(self) -> None:
        if self._rules_path is None:
            return

        try:
            signature = self._signature(self._rules_path)
        except OSError as exc:
            ctx.log.error(f"Cannot stat WP3 throttle rules: {exc}")
            return

        if signature in (
            self._accepted_signature,
            self._rejected_signature,
        ):
            return

        try:
            rules = load_rules(self._rules_path)
        except ProfileConfigError as exc:
            self._rejected_signature = signature
            ctx.log.error(
                "Rejected live WP3 throttle rules update; "
                f"keeping the last valid rules: {exc}"
            )
            return

        self._rules = rules
        self._accepted_signature = signature
        self._rejected_signature = None
        ctx.log.info(
            f"Reloaded {len(rules.rules)} WP3 throttle rule(s)"
        )

    @staticmethod
    def _signature(path: Path) -> tuple[int, int]:
        stat_result = path.stat()
        return (stat_result.st_mtime_ns, stat_result.st_size)


addons = [WP3Throttle()]
