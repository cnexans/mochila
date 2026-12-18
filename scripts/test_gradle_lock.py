"""Tests of scripts/gradle-lock.sh (`python3 -I -m unittest discover -s scripts -p 'test_gradle_lock.py'`).

Fix-3: two Gradle runs in the same checkout (lienzo :core:test and :sync:test, or libreta and lienzo through the
included sync/android build) wrote build/test-results at once and failed falsely. The lock serializes them."""
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "gradle-lock.sh"


class GradleLockTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.env = dict(os.environ, MOCHILA_GRADLE_LOCK=str(self.dir / "gradle.lock"))
        self.env.pop("MOCHILA_GRADLE_LOCK_HELD", None)

    def tearDown(self):
        self.tmp.cleanup()

    def run_locked(self, command: str, env=None) -> subprocess.CompletedProcess:
        return subprocess.run([str(SCRIPT), "/bin/sh", "-c", command], env=env or self.env, capture_output=True, text=True)

    def test_two_runs_never_overlap(self):
        log = self.dir / "log"
        step = f'echo start >> "{log}"; sleep 0.5; echo end >> "{log}"'
        runs = [subprocess.Popen([str(SCRIPT), "/bin/sh", "-c", step], env=self.env, stderr=subprocess.PIPE) for _ in range(2)]
        for r in runs:
            self.assertEqual(r.wait(20), 0)
        self.assertEqual(log.read_text().split(), ["start", "end", "start", "end"])
        self.assertFalse((self.dir / "gradle.lock").exists(), "released after the run")

    def test_the_command_status_is_kept_and_the_lock_released(self):
        self.assertEqual(self.run_locked("exit 3").returncode, 3)
        self.assertFalse((self.dir / "gradle.lock").exists())

    def test_reentrant_inside_a_locked_run(self):
        r = self.run_locked(f'"{SCRIPT}" /bin/sh -c "echo inner"')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "inner")

    def test_a_lock_of_a_finished_process_is_taken_over(self):
        p = subprocess.Popen(["true"])
        p.wait()
        lock = self.dir / "gradle.lock"
        lock.mkdir()
        (lock / "owner").write_text(f"{p.pid} Thu Jan  1 00:00:00 1970\n")
        r = self.run_locked("echo ran")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "ran")

    def test_a_live_holder_makes_the_next_run_wait_and_give_up(self):
        lock = self.dir / "gradle.lock"
        lock.mkdir()
        (lock / "owner").write_text(f"{os.getpid()} now\n")
        start = time.monotonic()
        r = self.run_locked("echo ran", env=dict(self.env, MOCHILA_GRADLE_LOCK_WAIT="1"))
        self.assertEqual(r.returncode, 75)
        self.assertEqual(r.stdout, "")
        self.assertIn("waiting", r.stderr)
        self.assertLess(time.monotonic() - start, 10)
        self.assertTrue(lock.exists(), "another run's lock is never removed")


if __name__ == "__main__":
    unittest.main()
