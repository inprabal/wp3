from __future__ import annotations

import ipaddress
import json
import os
from dataclasses import dataclass
from pathlib import Path
from typing import Any


CONFIG_VERSION = 1


class ProfileConfigError(ValueError):
    pass


def client_network() -> ipaddress.IPv4Network:
    value = os.environ.get("WP3_SUBNET")
    if not value:
        raise ProfileConfigError("WP3_SUBNET environment variable is required")
    try:
        network = ipaddress.ip_network(value, strict=True)
    except ValueError as exc:
        raise ProfileConfigError(f"invalid WP3_SUBNET: {exc}") from exc
    if not isinstance(network, ipaddress.IPv4Network):
        raise ProfileConfigError("WP3_SUBNET must be an IPv4 network")
    return network


@dataclass(frozen=True)
class NetworkProfile:
    name: str
    latency_ms: int
    download_kbps: int | None
    upload_kbps: int | None
    offline: bool = False


PROFILES = {
    "regular": NetworkProfile(
        name="regular",
        latency_ms=0,
        download_kbps=None,
        upload_kbps=None,
    ),
    "slow": NetworkProfile(
        name="slow",
        latency_ms=1000,
        download_kbps=512,
        upload_kbps=256,
    ),
    "degraded": NetworkProfile(
        name="degraded",
        latency_ms=3000,
        download_kbps=128,
        upload_kbps=64,
    ),
    "offline": NetworkProfile(
        name="offline",
        latency_ms=0,
        download_kbps=None,
        upload_kbps=None,
        offline=True,
    ),
}


@dataclass(frozen=True)
class ProfileRule:
    client_ip: str
    host: str
    profile: str


@dataclass(frozen=True)
class ProfileRules:
    rules: tuple[ProfileRule, ...]

    def match(self, client_ip: str, host: str) -> NetworkProfile | None:
        normalized_host = normalize_host(host)
        for rule in self.rules:
            if rule.client_ip == client_ip and rule.host == normalized_host:
                return PROFILES[rule.profile]
        return None

    def to_document(self) -> dict[str, Any]:
        return {
            "version": CONFIG_VERSION,
            "rules": [
                {
                    "client_ip": rule.client_ip,
                    "host": rule.host,
                    "profile": rule.profile,
                }
                for rule in self.rules
            ],
        }


def empty_rules() -> ProfileRules:
    return ProfileRules(rules=())


def normalize_client_ip(value: Any) -> str:
    if not isinstance(value, str):
        raise ProfileConfigError("client_ip must be a string")

    try:
        address = ipaddress.ip_address(value)
    except ValueError as exc:
        raise ProfileConfigError(f"invalid client_ip: {value}") from exc

    if not isinstance(address, ipaddress.IPv4Address):
        raise ProfileConfigError("client_ip must be IPv4")
    network = client_network()
    if address not in network:
        raise ProfileConfigError(
            f"client_ip must be inside {network}"
        )
    if address in (
        network.network_address,
        network.broadcast_address,
    ):
        raise ProfileConfigError("client_ip must be a usable host address")
    return str(address)


def normalize_host(value: Any) -> str:
    if not isinstance(value, str):
        raise ProfileConfigError("host must be a string")

    host = value.strip().rstrip(".").lower()
    if not host:
        raise ProfileConfigError("host must not be empty")
    if any(character in host for character in ("/", ":", "*", "?", "#")):
        raise ProfileConfigError(
            "host must be an exact hostname without scheme, port, path, or wildcard"
        )

    try:
        ascii_host = host.encode("idna").decode("ascii")
    except UnicodeError as exc:
        raise ProfileConfigError(f"invalid host: {value}") from exc

    if len(ascii_host) > 253:
        raise ProfileConfigError("host exceeds 253 characters")

    labels = ascii_host.split(".")
    for label in labels:
        if (
            not label
            or len(label) > 63
            or label.startswith("-")
            or label.endswith("-")
            or not all(character.isalnum() or character == "-" for character in label)
        ):
            raise ProfileConfigError(f"invalid host: {value}")
    return ascii_host


def normalize_profile(value: Any) -> str:
    if not isinstance(value, str) or value not in PROFILES:
        supported = ", ".join(PROFILES)
        raise ProfileConfigError(
            f"profile must be one of: {supported}"
        )
    return value


def parse_document(document: Any) -> ProfileRules:
    if not isinstance(document, dict):
        raise ProfileConfigError("configuration root must be an object")
    if set(document) != {"version", "rules"}:
        raise ProfileConfigError(
            "configuration must contain only version and rules"
        )
    if type(document["version"]) is not int or document["version"] != CONFIG_VERSION:
        raise ProfileConfigError(
            f"version must be integer {CONFIG_VERSION}"
        )
    if not isinstance(document["rules"], list):
        raise ProfileConfigError("rules must be an array")

    rules: list[ProfileRule] = []
    seen: set[tuple[str, str]] = set()
    for index, raw_rule in enumerate(document["rules"]):
        if not isinstance(raw_rule, dict):
            raise ProfileConfigError(f"rules[{index}] must be an object")
        if set(raw_rule) != {"client_ip", "host", "profile"}:
            raise ProfileConfigError(
                f"rules[{index}] must contain only client_ip, host, and profile"
            )

        rule = ProfileRule(
            client_ip=normalize_client_ip(raw_rule["client_ip"]),
            host=normalize_host(raw_rule["host"]),
            profile=normalize_profile(raw_rule["profile"]),
        )
        key = (rule.client_ip, rule.host)
        if key in seen:
            raise ProfileConfigError(
                f"duplicate rule for {rule.client_ip} and {rule.host}"
            )
        seen.add(key)
        rules.append(rule)

    rules.sort(key=lambda rule: (ipaddress.ip_address(rule.client_ip), rule.host))
    return ProfileRules(rules=tuple(rules))


def load_rules(path: Path) -> ProfileRules:
    try:
        with path.open(encoding="utf-8") as config_file:
            document = json.load(config_file)
    except json.JSONDecodeError as exc:
        raise ProfileConfigError(
            f"invalid JSON at line {exc.lineno}, column {exc.colno}"
        ) from exc
    except OSError as exc:
        raise ProfileConfigError(f"cannot read configuration: {exc}") from exc
    return parse_document(document)


def transfer_delay_seconds(byte_count: int, kbps: int | None) -> float:
    if type(byte_count) is not int or byte_count < 0:
        raise ValueError("byte_count must be a non-negative integer")
    if kbps is None or byte_count == 0:
        return 0.0
    if type(kbps) is not int or kbps <= 0:
        raise ValueError("kbps must be a positive integer or None")
    return byte_count * 8 / (kbps * 1000)


def request_delay_seconds(profile: NetworkProfile, byte_count: int) -> float:
    return (
        profile.latency_ms / 1000
        + transfer_delay_seconds(byte_count, profile.upload_kbps)
    )


def response_delay_seconds(profile: NetworkProfile, byte_count: int) -> float:
    return transfer_delay_seconds(byte_count, profile.download_kbps)


def render_document(rules: ProfileRules) -> str:
    return json.dumps(
        rules.to_document(),
        ensure_ascii=True,
        indent=2,
        sort_keys=True,
    ) + "\n"


def profile_summary(profile: NetworkProfile) -> str:
    if profile.offline:
        return "terminate matching flows"
    latency = f"{profile.latency_ms} ms latency"
    download = (
        "unlimited download"
        if profile.download_kbps is None
        else f"{profile.download_kbps} Kbit/s download"
    )
    upload = (
        "unlimited upload"
        if profile.upload_kbps is None
        else f"{profile.upload_kbps} Kbit/s upload"
    )
    return f"{latency}; {download}; {upload}"
