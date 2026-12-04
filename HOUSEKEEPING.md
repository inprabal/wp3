# WP3 Housekeeping

## Purpose

`wp3-housekeeping.sh` prevents completed mitmproxy captures, verifier reports
and diagnostic baselines from growing without bound. Full `.flows` captures
are the primary storage and privacy concern because they may contain complete
intercepted traffic.

The script is dry-run-first. It does not make full flow capture optional; that
is a separate future control.

## Default retention

| Artifact | Default |
|---|---|
| Active mitmproxy run | Always retained |
| Completed mitmproxy runs | Five newest timestamps |
| Verifier reports | Twenty newest `wp3-verify-*.txt` files |
| Baselines | Delegated to `wp3-baseline-cleanup.sh` |
| Deployment backups | Reported, never deleted automatically |

A proxy run is grouped by timestamp across these known files:

- `mitmproxy/.state/mitmdump-<timestamp>.log`
- `mitmproxy/.state/mitmdump-<timestamp>.flows`
- `mitmproxy/.state/diagnostic-<timestamp>.jsonl`

Only regular files matching those exact patterns are eligible. Configuration,
CA and private-key material, throttle rules, PID files, lifecycle markers,
locks and current-run metadata are outside the deletion set.

## Dry run

From the project root:

```bash
bash ./wp3-housekeeping.sh
```

Review every `[WOULD DELETE]` entry and the final selected file and byte
totals. A dry run does not delete proxy runs, reports or baselines.

## Apply

After reviewing the current dry-run output:

```bash
bash ./wp3-housekeeping.sh --apply
```

Apply mode deletes only the listed eligible files and invokes
`wp3-baseline-cleanup.sh --apply` for its independent baseline policy.

## Safety behavior

The script fails closed when:

- a managed housekeeping directory is a symlink or non-directory;
- the baseline cleanup helper is missing or not executable;
- retention values are not positive integers;
- `current-run.env` exists but has invalid log metadata;
- a live mitmdump PID exists without current-run metadata;
- an eligible path is a symlink or not a regular file;
- another housekeeping process holds the lock.

The active run timestamp is derived from the exact log file recorded in
`current-run.env` and is never counted as one of the five retained completed
runs.

## Retention overrides

For a one-off operation, positive retention counts can be overridden:

```bash
WP3_HOUSEKEEPING_KEEP_PROXY_RUNS=7 \
WP3_HOUSEKEEPING_KEEP_REPORTS=30 \
bash ./wp3-housekeeping.sh
```

Repeat the same environment values with `--apply` only after reviewing that
dry run.

## Verification

After apply:

1. Confirm the active run files still exist when mitmproxy is running.
2. Confirm at most five completed timestamp groups remain under the default.
3. Confirm at most twenty verifier reports remain under the default.
4. Confirm CA material, `throttle-rules.json`, runtime metadata and deployment
   backups remain.
5. Run:

   ```bash
   bash ./wp3-verify.sh
   ```

6. Exercise one authorized HTTP and HTTPS request when managed mode is active.

## Failure recovery

Stop immediately if apply exits nonzero. Do not rerun with elevated privileges
until the named ownership, metadata or path problem is understood. The script
does not maintain a recycle directory, so deleted captures and reports must be
restored from an operator-managed backup if they are needed later.
