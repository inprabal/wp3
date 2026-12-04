from __future__ import annotations

import os
import subprocess
import tempfile
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
HOUSEKEEPING_SCRIPT = REPOSITORY_ROOT / "wp3-housekeeping.sh"


class HousekeepingTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary_directory = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary_directory.name)
        self.state = self.root / "mitmproxy" / ".state"
        self.reports = self.root / "reports"
        self.baselines = self.root / "baseline"
        self.state.mkdir(parents=True)
        self.reports.mkdir()
        self.baselines.mkdir()

        self.baseline_log = self.root / "baseline-cleanup.log"
        self.baseline_cleanup = self.root / "baseline-cleanup.sh"
        self.baseline_cleanup.write_text(
            "#!/usr/bin/env bash\n"
            "printf '%s\\n' \"$*\" > \"$BASELINE_LOG\"\n",
            encoding="utf-8",
        )
        self.baseline_cleanup.chmod(0o755)

    def tearDown(self) -> None:
        self.temporary_directory.cleanup()

    def create_proxy_run(self, timestamp: str) -> None:
        for name in (
            f"mitmdump-{timestamp}.log",
            f"mitmdump-{timestamp}.flows",
            f"diagnostic-{timestamp}.jsonl",
        ):
            (self.state / name).write_text(name, encoding="utf-8")

    def create_fixture(self) -> tuple[str, str]:
        timestamps = [
            "20261204-120000",
            "20261204-110000",
            "20261204-100000",
            "20261204-090000",
            "20261204-080000",
            "20261204-070000",
            "20261204-060000",
        ]
        for timestamp in timestamps:
            self.create_proxy_run(timestamp)

        active_timestamp = timestamps[0]
        active_log = self.state / f"mitmdump-{active_timestamp}.log"
        (self.state / "current-run.env").write_text(
            f"LOG_FILE={active_log}\n",
            encoding="utf-8",
        )

        for index in range(21):
            timestamp = f"202612{index + 1:02}-120000"
            (self.reports / f"wp3-verify-{timestamp}.txt").write_text(
                str(index),
                encoding="utf-8",
            )
        return active_timestamp, timestamps[-1]

    def run_housekeeping(
        self,
        *arguments: str,
    ) -> subprocess.CompletedProcess[str]:
        environment = os.environ.copy()
        environment.update(
            {
                "WP3_HOUSEKEEPING_ROOT": str(self.root),
                "WP3_BASELINE_CLEANUP": str(self.baseline_cleanup),
                "BASELINE_LOG": str(self.baseline_log),
            }
        )
        return subprocess.run(
            ["bash", str(HOUSEKEEPING_SCRIPT), *arguments],
            check=False,
            capture_output=True,
            text=True,
            env=environment,
        )

    def test_dry_run_reports_without_deleting(self) -> None:
        _, oldest_timestamp = self.create_fixture()

        result = self.run_housekeeping()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Mode: DRY-RUN", result.stdout)
        self.assertIn(
            f"[WOULD DELETE] {self.state}/mitmdump-{oldest_timestamp}.flows",
            result.stdout,
        )
        self.assertTrue(
            (self.state / f"mitmdump-{oldest_timestamp}.flows").exists()
        )
        self.assertEqual(self.baseline_log.read_text(encoding="utf-8"), "\n")

    def test_apply_preserves_active_and_five_completed_runs(self) -> None:
        active_timestamp, oldest_timestamp = self.create_fixture()

        result = self.run_housekeeping("--apply")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(
            (self.state / f"mitmdump-{active_timestamp}.flows").exists()
        )
        self.assertFalse(
            (self.state / f"mitmdump-{oldest_timestamp}.flows").exists()
        )
        remaining_flows = list(self.state.glob("mitmdump-*.flows"))
        self.assertEqual(len(remaining_flows), 6)
        remaining_reports = list(self.reports.glob("wp3-verify-*.txt"))
        self.assertEqual(len(remaining_reports), 20)
        self.assertEqual(
            self.baseline_log.read_text(encoding="utf-8"),
            "--apply\n",
        )

    def test_malformed_current_run_metadata_refuses_cleanup(self) -> None:
        _, oldest_timestamp = self.create_fixture()
        (self.state / "current-run.env").write_text(
            "LOG_FILE=unexpected.log\n",
            encoding="utf-8",
        )

        result = self.run_housekeeping("--apply")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "ERROR: Invalid LOG_FILE in current-run metadata.",
            result.stderr,
        )
        self.assertTrue(
            (self.state / f"mitmdump-{oldest_timestamp}.flows").exists()
        )

    def test_running_proxy_without_metadata_refuses_cleanup(self) -> None:
        self.create_proxy_run("20261204-120000")
        (self.state / "mitmdump.pid").write_text(
            f"{os.getpid()}\n",
            encoding="utf-8",
        )

        result = self.run_housekeeping("--apply")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "ERROR: Running mitmdump has no current-run metadata",
            result.stderr,
        )
        self.assertTrue(
            (self.state / "mitmdump-20261204-120000.flows").exists()
        )

    def test_incomplete_historical_run_does_not_abort_cleanup(self) -> None:
        timestamps = [f"2026120{day}-120000" for day in range(1, 7)]
        for timestamp in timestamps:
            self.create_proxy_run(timestamp)
        (self.state / f"diagnostic-{timestamps[0]}.jsonl").unlink()

        result = self.run_housekeeping()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            f"mitmdump-{timestamps[0]}.log",
            result.stdout,
        )
        self.assertIn("Selected files: 2", result.stdout)


if __name__ == "__main__":
    unittest.main()
