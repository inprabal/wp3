from __future__ import annotations

from typing import Any

from mitmproxy import ctx


class WP3ResponseModifier:
    def load(self, loader: Any) -> None:
        ctx.log.info(
            "WP3 response-modifier placeholder loaded; responses are unchanged."
        )


addons = [WP3ResponseModifier()]
