from __future__ import annotations

import json
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from mitmproxy import ctx, exceptions, http


STARTED_KEY = "wp3_diagnostic_started"


class WP3Diagnostic:
    def load(self, loader: Any) -> None:
        loader.add_option(
            name="wp3_diagnostic_log",
            typespec=str,
            default="",
            help="Absolute path to the WP3 HTTP diagnostic JSONL log.",
        )

    def configure(self, updated: set[str]) -> None:
        if "wp3_diagnostic_log" not in updated:
            return

        log_path = Path(ctx.options.wp3_diagnostic_log)
        if not log_path.is_absolute():
            raise exceptions.OptionsError(
                "wp3_diagnostic_log must be an absolute path"
            )
        if not log_path.is_file():
            raise exceptions.OptionsError(
                f"wp3_diagnostic_log does not exist: {log_path}"
            )
        if not os.access(log_path, os.W_OK):
            raise exceptions.OptionsError(
                f"wp3_diagnostic_log is not writable: {log_path}"
            )

    def request(self, flow: http.HTTPFlow) -> None:
        flow.metadata[STARTED_KEY] = time.monotonic()

    def response(self, flow: http.HTTPFlow) -> None:
        self._write_record(
            flow,
            event="response",
            status_code=flow.response.status_code if flow.response else None,
        )

    def error(self, flow: http.HTTPFlow) -> None:
        self._write_record(
            flow,
            event="error",
            error=flow.error.msg if flow.error else "unknown error",
        )

    def _write_record(
        self,
        flow: http.HTTPFlow,
        *,
        event: str,
        status_code: int | None = None,
        error: str | None = None,
    ) -> None:
        client_address = flow.client_conn.peername
        server_address = flow.server_conn.address
        started = flow.metadata.get(STARTED_KEY)
        duration_ms = None
        if isinstance(started, (int, float)):
            duration_ms = round((time.monotonic() - started) * 1000, 3)

        record: dict[str, Any] = {
            "timestamp": datetime.now(timezone.utc).isoformat(
                timespec="milliseconds"
            ),
            "event": event,
            "flow_id": flow.id,
            "client_ip": client_address[0] if client_address else None,
            "method": flow.request.method,
            "scheme": flow.request.scheme,
            "host": flow.request.pretty_host,
            "port": flow.request.port,
            "path": flow.request.path.split("?", 1)[0],
            "original_destination": (
                f"{server_address[0]}:{server_address[1]}"
                if server_address
                else None
            ),
            "status_code": status_code,
            "duration_ms": duration_ms,
            "error": error,
        }

        log_path = Path(ctx.options.wp3_diagnostic_log)
        try:
            with log_path.open("a", encoding="utf-8") as log_file:
                log_file.write(
                    json.dumps(
                        record,
                        ensure_ascii=True,
                        separators=(",", ":"),
                        sort_keys=True,
                    )
                )
                log_file.write("\n")
        except OSError as exc:
            ctx.log.error(f"Failed to write WP3 diagnostic log: {exc}")
            raise


addons = [WP3Diagnostic()]
