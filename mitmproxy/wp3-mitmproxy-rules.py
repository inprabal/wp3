#!/usr/bin/env python3

from __future__ import annotations

import argparse
import fcntl
import os
import sys
import tempfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
ADDON_DIR = SCRIPT_DIR / "addons"
sys.path.insert(0, str(ADDON_DIR))

from wp3_profiles import (  # noqa: E402
    PROFILES,
    ProfileConfigError,
    ProfileRule,
    ProfileRules,
    empty_rules,
    load_rules,
    normalize_client_ip,
    normalize_host,
    normalize_profile,
    profile_summary,
    render_document,
)


DEFAULT_RULES_FILE = SCRIPT_DIR / ".state" / "throttle-rules.json"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Manage live WP3 mitmproxy throttle profile rules."
    )
    parser.add_argument(
        "--file",
        type=Path,
        default=DEFAULT_RULES_FILE,
        help=f"rules file (default: {DEFAULT_RULES_FILE})",
    )
    subparsers = parser.add_subparsers(dest="action", required=True)

    subparsers.add_parser("profiles", help="show built-in profiles")
    subparsers.add_parser("list", help="show the current rules")
    subparsers.add_parser("validate", help="validate the current rules")

    set_parser = subparsers.add_parser(
        "set",
        help="add or replace one exact client/host rule",
    )
    add_rule_arguments(set_parser)

    remove_parser = subparsers.add_parser(
        "remove",
        help="remove one exact client/host rule",
    )
    remove_parser.add_argument("client_ip")
    remove_parser.add_argument("host")
    remove_parser.add_argument(
        "--apply",
        action="store_true",
        help="write the planned change",
    )

    clear_parser = subparsers.add_parser("clear", help="remove all rules")
    clear_parser.add_argument(
        "--apply",
        action="store_true",
        help="write the planned change",
    )
    return parser


def add_rule_arguments(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("client_ip")
    parser.add_argument("host")
    parser.add_argument("profile", choices=tuple(PROFILES))
    parser.add_argument(
        "--apply",
        action="store_true",
        help="write the planned change",
    )


def ensure_rules_file(path: Path) -> None:
    if path.exists():
        if path.is_symlink() or not path.is_file():
            raise ProfileConfigError(
                f"rules path must be a regular file: {path}"
            )
        return

    path.parent.mkdir(mode=0o750, parents=True, exist_ok=True)
    write_rules(path, empty_rules())


def write_rules(path: Path, rules: ProfileRules) -> None:
    path.parent.mkdir(mode=0o750, parents=True, exist_ok=True)
    existing_owner = None
    if path.exists():
        stat_result = path.stat()
        existing_owner = (stat_result.st_uid, stat_result.st_gid)
    file_descriptor, temporary_name = tempfile.mkstemp(
        dir=path.parent,
        prefix=f".{path.name}.",
    )
    temporary_path = Path(temporary_name)
    try:
        with os.fdopen(file_descriptor, "w", encoding="utf-8") as output:
            output.write(render_document(rules))
            output.flush()
            os.fsync(output.fileno())
        os.chmod(temporary_path, 0o640)
        if existing_owner is not None and os.geteuid() == 0:
            os.chown(temporary_path, *existing_owner)
        os.replace(temporary_path, path)
        directory_descriptor = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory_descriptor)
        finally:
            os.close(directory_descriptor)
    finally:
        if temporary_path.exists():
            temporary_path.unlink()


def set_rule(
    rules: ProfileRules,
    client_ip: str,
    host: str,
    profile: str,
) -> ProfileRules:
    normalized_client = normalize_client_ip(client_ip)
    normalized_host = normalize_host(host)
    normalized_profile = normalize_profile(profile)
    retained = [
        rule
        for rule in rules.rules
        if (rule.client_ip, rule.host)
        != (normalized_client, normalized_host)
    ]
    retained.append(
        ProfileRule(
            client_ip=normalized_client,
            host=normalized_host,
            profile=normalized_profile,
        )
    )
    return ProfileRules(
        rules=tuple(
            sorted(retained, key=lambda rule: (rule.client_ip, rule.host))
        )
    )


def remove_rule(
    rules: ProfileRules,
    client_ip: str,
    host: str,
) -> ProfileRules:
    normalized_client = normalize_client_ip(client_ip)
    normalized_host = normalize_host(host)
    retained = tuple(
        rule
        for rule in rules.rules
        if (rule.client_ip, rule.host)
        != (normalized_client, normalized_host)
    )
    if len(retained) == len(rules.rules):
        raise ProfileConfigError(
            f"no rule exists for {normalized_client} and {normalized_host}"
        )
    return ProfileRules(rules=retained)


def mutate_rules(
    path: Path,
    action: str,
    client_ip: str | None,
    host: str | None,
    profile: str | None,
    apply: bool,
) -> None:
    ensure_rules_file(path)
    lock_path = path.with_suffix(f"{path.suffix}.lock")
    with lock_path.open("a", encoding="utf-8") as lock_file:
        if os.geteuid() == 0:
            rules_stat = path.stat()
            os.chown(lock_path, rules_stat.st_uid, rules_stat.st_gid)
            os.chmod(lock_path, 0o640)
        fcntl.flock(lock_file, fcntl.LOCK_EX)
        rules = load_rules(path)
        if action == "set":
            assert client_ip is not None
            assert host is not None
            assert profile is not None
            updated = set_rule(rules, client_ip, host, profile)
        elif action == "remove":
            assert client_ip is not None
            assert host is not None
            updated = remove_rule(rules, client_ip, host)
        else:
            updated = empty_rules()

        print("Planned throttle rules:")
        print(render_document(updated), end="")
        if not apply:
            print("Dry run only. Re-run with --apply to write the rules.")
            return

        write_rules(path, updated)
        print(f"Updated {path}")
        print("The next matching flow will use the new rules.")


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    path = args.file.resolve()

    try:
        if args.action == "profiles":
            for profile in PROFILES.values():
                print(f"{profile.name}: {profile_summary(profile)}")
            return 0

        if args.action == "list":
            ensure_rules_file(path)
            print(render_document(load_rules(path)), end="")
            return 0

        if args.action == "validate":
            rules = load_rules(path)
            print(f"Valid throttle rules: {len(rules.rules)}")
            return 0

        mutate_rules(
            path=path,
            action=args.action,
            client_ip=getattr(args, "client_ip", None),
            host=getattr(args, "host", None),
            profile=getattr(args, "profile", None),
            apply=args.apply,
        )
        return 0
    except (OSError, ProfileConfigError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
