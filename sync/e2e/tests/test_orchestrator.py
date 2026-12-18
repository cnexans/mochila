"""Tests of the e2e orchestrator without devices: QR rewriting, bridging, redaction, locks, verification, and full
scenarios against the fake world (`python3 -I -m unittest discover -s sync/e2e/tests`, or `make -C sync e2e-selftest`)."""
import contextlib
import io
import importlib.util
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("orchestrator", HERE.parent / "orchestrator.py")
o = importlib.util.module_from_spec(spec)
sys.modules["orchestrator"] = o
spec.loader.exec_module(o)

CORPUS = o.SYNC_DIR / "conformance" / "pairing" / "uris.json"


def run(*argv: str) -> tuple[int, str, Path]:
    art = Path(tempfile.mkdtemp(prefix="e2e-selftest-"))
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        code = o.main(["--artifacts", str(art), "run", "--driver", "fake", "--step-timeout", "5", *argv])
    return code, out.getvalue(), art


class QRTests(unittest.TestCase):
    def test_corpus_uris_parse_and_rewrite_to_themselves(self):
        for case in json.loads(CORPUS.read_text())["valid"]:
            q = o.parse_qr(case["uri"])
            self.assertEqual(q["pin"], case["pin"], case["name"])
            self.assertEqual([list(e) for e in q["endpoints"]], case["endpoints"], case["name"])
            self.assertEqual(o.rewrite_qr(case["uri"], None), case["uri"], case["name"])

    def test_rewrite_changes_only_the_endpoint(self):
        uri = json.loads(CORPUS.read_text())["valid"][0]["uri"]
        new = o.rewrite_qr(uri, ("10.0.2.2", 47310))
        a, b = o.parse_qr(uri), o.parse_qr(new)
        self.assertEqual(b["endpoints"], [("10.0.2.2", 47310)])
        for k in ("app", "pin", "challenge", "expires"):
            self.assertEqual(a[k], b[k])

    def test_wrong_pin_differs_and_stays_well_formed(self):
        uri = json.loads(CORPUS.read_text())["valid"][0]["uri"]
        pin = o.parse_qr(uri)["pin"]
        bad = o.rewrite_qr(uri, None, o.wrong_pin(pin))
        self.assertNotEqual(o.parse_qr(bad)["pin"], pin)

    def test_ipv6_endpoints_are_bracketed(self):
        self.assertEqual(o.format_endpoint("fe80::1", 5), "[fe80::1]:5")

    def test_garbage_is_refused(self):
        with self.assertRaises(o.HarnessError):
            o.parse_qr("https://example.com")


class BridgeTests(unittest.TestCase):
    def nets(self, pair):
        return o.assign_network(o.PAIRS[pair], 47000, {"android": "emulator-5584", "android2": "emulator-5590"})

    def test_apple_pairs_use_bonjour(self):
        for pair in ("mac-ipad", "ipad-ipad"):
            n = self.nets(pair)
            x, y = o.PAIRS[pair]
            self.assertIsNone(o.endpoint_for(n[x], n[y]))
            self.assertIsNone(o.endpoint_for(n[y], n[x]))
            self.assertFalse(o.needs_fixed_ports(o.PAIRS[pair]))

    def test_mac_and_emulator(self):
        n = self.nets("mac-android")
        self.assertEqual(o.endpoint_for(n["android"], n["mac"]), ("10.0.2.2", n["mac"].listen_port))
        self.assertEqual(o.endpoint_for(n["mac"], n["android"]), ("127.0.0.1", n["android"].forward_port))

    def test_two_emulators_go_through_the_host_forward(self):
        n = self.nets("android-android")
        self.assertEqual(o.endpoint_for(n["android"], n["android2"]), ("10.0.2.2", n["android2"].forward_port))
        self.assertEqual(o.endpoint_for(n["android2"], n["android"]), ("10.0.2.2", n["android"].forward_port))

    def test_each_side_advertises_how_the_other_reaches_it(self):
        """The endpoint hook is the device's own advertised endpoint (QR ep, PAIR_HELLO): for an emulator that is its
        host forward, for the Mac its listener as the emulator sees the host."""
        n = self.nets("android-android")
        self.assertEqual(o.advertised_endpoint(n["android"], n["android2"]), ("10.0.2.2", n["android"].forward_port))
        self.assertEqual(o.advertised_endpoint(n["android2"], n["android"]), ("10.0.2.2", n["android2"].forward_port))
        n = self.nets("mac-android")
        self.assertEqual(o.advertised_endpoint(n["android"], n["mac"]), ("127.0.0.1", n["android"].forward_port))
        self.assertEqual(o.advertised_endpoint(n["mac"], n["android"]), ("10.0.2.2", n["mac"].listen_port))

    def test_ports_are_distinct_per_side(self):
        for pair in o.PAIRS:
            n = self.nets(pair)
            ports = [p for net in n.values() for p in (net.listen_port, net.forward_port) if p]
            self.assertEqual(len(ports), len(set(ports)), pair)

    def test_never_drives_the_users_emulator(self):
        net = o.SideNet("android", 1, 2, "emulator-5554")
        with tempfile.TemporaryDirectory() as d, self.assertRaises(o.HarnessError):
            o.AdbSide("android", o.APPS["libreta"], net, Path(d), "A=android", "adb", [])


class AdbTimeoutTests(unittest.TestCase):
    """A wedged emulator (adb never answers) fails the direction quickly instead of hanging the run with its locks."""

    def setUp(self):
        self.saved = o.ADB_TIMEOUT
        o.ADB_TIMEOUT = 0.5

    def tearDown(self):
        o.ADB_TIMEOUT = self.saved

    def side(self, d: Path) -> "o.AdbSide":
        adb = d / "adb"
        adb.write_text("#!/bin/bash\nexec sleep 30\n")
        adb.chmod(0o755)
        return o.AdbSide("android", o.APPS["libreta"], o.SideNet("android", 1, 2, "emulator-5598"), d, "A=android",
                         str(adb), [])

    def test_run_as_exec_out_and_forward_are_bounded(self):
        import time
        with tempfile.TemporaryDirectory() as d:
            side = self.side(Path(d))
            for call in (lambda: side._run_as("true"), lambda: side._get("files/x"),
                         lambda: side._adb("forward", "tcp:1", "tcp:2")):
                started = time.monotonic()
                with self.assertRaises(o.HarnessError) as e:
                    call()
                self.assertLess(time.monotonic() - started, 10)
                self.assertIn("did not answer", str(e.exception))
            # Best-effort cleanup calls (check=False) do not raise, so teardown proceeds.
            self.assertEqual(side._adb("forward", "--remove", "tcp:1", check=False), b"")


class AndroidRestartTests(unittest.TestCase):
    """The offline-conflict restart on an emulator: the orchestrator ends the instrumentation session, force-stops the
    app and starts a new session on the same library, whose step numbering goes on (`firstSeq`)."""

    class Device(o.AdbSide):
        """AdbSide over an in-memory `files/mochila-e2e` (no adb): a command file is answered at once, like the
        driver; `_spawn` is a new session that writes ready.json."""

        def __init__(self, d: Path):
            super().__init__("android", o.APPS["libreta"], o.SideNet("android", 1, 2, "emulator-5598"), d, "A=android",
                             "adb", [])
            self.files: dict[str, bytes] = {"library/libreta.sqlite": b"db"}
            self.calls: list = []
            self.sessions = 0

        def _adb(self, *args, input=None, check=True):
            self.calls.append(args)
            return b""

        def _run_as(self, script, check=True):
            self.calls.append(("run-as", script))
            if script.startswith("rm -f"):
                for name in list(self.files):
                    if name == "ready.json" or name.startswith(("cmd-", "done-")):
                        del self.files[name]
            return b""

        def _put(self, name, data):
            self.files[name] = data
            if name.startswith("cmd-"):
                cmd = json.loads(data)
                self.files[f"done-{cmd['seq']}.json"] = json.dumps({"seq": cmd["seq"], "ok": True, "out": {}}).encode()

        def _get(self, path):
            return self.files.get(path.removeprefix(self.DIR + "/"))

        def _spawn(self):
            self.sessions += 1
            self.proc = None
            self.files["ready.json"] = b'{"ok": true}'

    def test_relaunch_force_stops_and_starts_a_new_session_on_the_same_library(self):
        with tempfile.TemporaryDirectory() as d:
            side = self.Device(Path(d))
            side.start({"MOCHILA_SYNC_E2E": "1"})
            side.send("status", {})
            out = side.send("relaunch", {})
            self.assertEqual(out, {"restarted": True})
            self.assertEqual(side.sessions, 2)
            self.assertIn(("shell", "am", "force-stop", o.APPS["libreta"].android_package), side.calls)
            self.assertEqual(json.loads(side.files["config.json"])["firstSeq"], 3, "the new session starts at step 3")
            self.assertEqual(side.files["library/libreta.sqlite"], b"db", "the library survives the restart")
            side.send("status", {})
            self.assertIn("done-3.json", side.files)
            self.assertNotIn(("run-as", f"rm -rf {side.DIR}"), side.calls[2:], "only the start clears the exchange")
            side.timeline.close()


class RedactionAndCountersTests(unittest.TestCase):
    def test_redact(self):
        text = ("pin 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08 doc "
                "123e4567-e89b-42d3-a456-426614174000 at 192.0.2.20 qr mochila-sync:1?app=libreta&ep=x")
        r = o.redact(text, ["Mi tesis"])
        for secret in ("9f86d081", "123e4567", "192.0.2", "mochila-sync:1?"):
            self.assertNotIn(secret, r)

    def test_redact_hides_registered_device_names(self):
        o.register_names("Mac de Ana Ejemplo", "ana-mac")
        try:
            r = o.redact("waitUpToDate {\"title\": \"Al día con Mac de Ana Ejemplo\"} host ana-mac.local")
            self.assertNotIn("Ana", r)
            self.assertNotIn("ana-mac", r)
            self.assertIn("<device>", r)
            self.assertEqual(o.redact_names("A=mac capacity Mac de Ana Ejemplo · 3 MB"), "A=mac capacity <device> · 3 MB")
        finally:
            o._NAMES.clear()

    def test_document_bytes_takes_the_last_session(self):
        log = "sync session end=done bytesIn=10 bytesOut=5\nsync round outcome=success\nsync session end=done bytesIn=0 bytesOut=0\n"
        self.assertEqual(o.document_bytes(log), 0)
        self.assertEqual(o.document_bytes(log.rsplit("\n", 2)[0]), 15)
        self.assertIsNone(o.document_bytes("sync round outcome=success"))


class AndroidEmuScriptTests(unittest.TestCase):
    """android_emu.sh under macOS /bin/bash 3.2 (`set -u`) against a fake SDK: both boot modes reach the emulator."""

    def boot(self, mode: str, emulator: str | None = None, expect: int = 0) -> list[str] | str:
        with tempfile.TemporaryDirectory() as sdk:
            sdk = Path(sdk)
            (sdk / "platform-tools").mkdir()
            (sdk / "emulator").mkdir()
            adb = sdk / "platform-tools" / "adb"
            adb.write_text(f"""#!/bin/bash
case "$*" in
  devices) echo "List of devices attached" ;;
  *"getprop sys.boot_completed"*) [ -f "{sdk}/args" ] && echo 1 ;;
  *"getprop init.svc.bootanim"*) echo stopped ;;
  *"pm path android"*) echo package:/system/framework/framework-res.apk ;;
esac
exit 0
""")
            emu = sdk / "emulator" / "emulator"
            emu.write_text(emulator or f'#!/bin/bash\nprintf "%s\\n" "$@" > "{sdk}/args.tmp" && mv "{sdk}/args.tmp" "{sdk}/args"\n')
            for f in (adb, emu):
                f.chmod(0o755)
            r = subprocess.run(["/bin/bash", str(o.E2E_DIR / "android_emu.sh"), "boot", "libreta", "libreta_e2e", "5598", mode],
                               env=dict(os.environ, ANDROID_HOME=str(sdk)), capture_output=True, text=True, timeout=60,
                               stdin=subprocess.DEVNULL, start_new_session=True)  # no console, like the orchestrator
            self.assertEqual(r.returncode, expect, r.stderr)
            return (sdk / "args").read_text().split() if expect == 0 else r.stderr

    def test_boot_starts_the_emulator_without_a_console(self):
        """No console session (stdin is not a terminal, new session): nohup used to exit with «can't detach from
        console» and the boot polled for minutes. The emulator must start and keep running after the script exits."""
        import time
        with tempfile.TemporaryDirectory() as d:
            alive = Path(d) / "alive"
            body = (f'#!/bin/bash\nprintf "%s\\n" "$@" > "$ANDROID_HOME/args.tmp" && mv "$ANDROID_HOME/args.tmp" '
                    f'"$ANDROID_HOME/args"\nsleep 1\ntouch "{alive}"\n')
            self.assertIn("libreta_e2e", self.boot("writable", body))
            for _ in range(50):
                if alive.exists():
                    break
                time.sleep(0.1)
            self.assertTrue(alive.exists(), "the emulator was killed when the boot script exited")

    def test_an_emulator_that_exits_fails_the_boot_at_once(self):
        import time
        started = time.monotonic()
        err = self.boot("writable", "#!/bin/bash\necho 'PANIC: unknown AVD' >&2\nexit 1\n", expect=1)
        self.assertLess(time.monotonic() - started, 20)
        self.assertIn("exited before booting", err)
        self.assertIn("PANIC: unknown AVD", err + "")

    def test_writable_boot_with_an_empty_extra_array(self):
        args = self.boot("writable")
        self.assertIn("libreta_e2e", args)
        self.assertNotIn("-read-only", args)

    def test_read_only_boot(self):
        self.assertIn("-read-only", self.boot("read-only"))

    def test_install_uninstalls_first_so_clones_get_their_own_identity(self):
        """Two -read-only clones of one AVD keep the old install and its keystore key under `install -r`: the
        install step must uninstall the app (and its test APK) before installing."""
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            sdk, repo = d / "sdk", d / "repo"
            (sdk / "platform-tools").mkdir(parents=True)
            (sdk / "emulator").mkdir()
            adb = sdk / "platform-tools" / "adb"
            adb.write_text(f'#!/bin/bash\necho "$*" >> "{d}/adb.log"\nexit 0\n')
            adb.chmod(0o755)
            r = subprocess.run(["/bin/bash", str(o.E2E_DIR / "android_emu.sh"), "install", "libreta", "emulator-5598"],
                               env=dict(os.environ, ANDROID_HOME=str(sdk)), capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            calls = (d / "adb.log").read_text().splitlines()
            self.assertEqual([c.split()[2] for c in calls], ["uninstall", "uninstall", "install", "install"], calls)
            self.assertEqual(calls[1], "-s emulator-5598 uninstall dev.libreta.app")
            self.assertFalse(any(" -r " in c for c in calls), "never install over a kept copy")


class DeadlineScriptTests(unittest.TestCase):
    """scripts/deadline.sh (make swift-test, conformance-swift): a hung test run ends with its whole process group,
    so no xctest child outlives it with parent PID 1."""

    SCRIPT = o.SYNC_DIR / "scripts" / "deadline.sh"

    def test_a_hung_command_and_its_children_end_at_the_deadline(self):
        import time
        with tempfile.TemporaryDirectory() as d:
            pidfile = Path(d) / "child"
            started = time.monotonic()
            r = subprocess.run([str(self.SCRIPT), "1", "/bin/bash", "-c", f"sleep 300 & echo $! > {pidfile}; wait"],
                               capture_output=True, text=True, timeout=30)
            self.assertEqual(r.returncode, 124, r.stderr)
            self.assertLess(time.monotonic() - started, 15)
            self.assertIn("still running after 1 s", r.stderr)
            child = int(pidfile.read_text())
            for _ in range(20):
                try:
                    os.kill(child, 0)
                except ProcessLookupError:
                    break
                time.sleep(0.25)
            else:
                os.kill(child, 9)
                self.fail("the child of the hung command outlived the deadline")

    def test_status_passes_through_and_stragglers_end(self):
        import time
        self.assertEqual(subprocess.run([str(self.SCRIPT), "30", "/bin/bash", "-c", "exit 3"], timeout=30).returncode, 3)
        with tempfile.TemporaryDirectory() as d:
            pidfile = Path(d) / "child"
            r = subprocess.run([str(self.SCRIPT), "30", "/bin/bash", "-c", f"sleep 300 & echo $! > {pidfile}"],
                               capture_output=True, text=True, timeout=30)
            self.assertEqual(r.returncode, 0, r.stderr)
            child = int(pidfile.read_text())
            time.sleep(0.5)
            with self.assertRaises(ProcessLookupError, msg="a straggler of the exited command kept running"):
                os.kill(child, 0)


class RunDriverTests(unittest.TestCase):
    """A hung driver script becomes a HarnessError (its platform is blocked), never a traceback that ends the run."""

    def test_a_timeout_is_a_harness_error(self):
        import time
        with tempfile.TemporaryDirectory() as d:
            script = Path(d) / "hang.sh"
            script.write_text("#!/bin/bash\nsleep 30\n")
            script.chmod(0o755)
            log = Path(d) / "log.txt"
            started = time.monotonic()
            with self.assertRaises(o.HarnessError) as ctx:
                o.run_driver(str(script), "boot", "libreta", log=log, timeout=0.5)
            self.assertLess(time.monotonic() - started, 10)
            self.assertIn("timed out after 0.5s", str(ctx.exception))
            self.assertIn(str(log), str(ctx.exception))

    def test_ios_boot_is_bounded_below_the_driver_timeout(self):
        import re
        src = (o.E2E_DIR / "ios_sim.sh").read_text()
        boot = next(l for l in src.splitlines() if "simctl boot " in l)
        status = next(l for l in src.splitlines() if "simctl bootstatus" in l)
        alarms = [int(re.search(r"alarm (\d+); exec @ARGV' xcrun simctl boot", boot).group(1)),
                  int(re.search(r"alarm (\d+); exec @ARGV' xcrun simctl bootstatus", status).group(1))]
        self.assertGreater(o.IOS_BOOT_TIMEOUT, sum(alarms))


class PrepareTests(unittest.TestCase):
    """Real-driver preparation with the platform drivers stubbed: failures stay per platform."""

    def runner(self, art: Path, pairs: str, skip_build=True):
        import argparse
        args = argparse.Namespace(app="libreta", pairs=pairs, directions="ab", driver="real", inject=None, fail_step=None,
                                  base_port=47310, free_mb=None, step_timeout=5, lock_wait=0, skip_build=skip_build,
                                  keep_devices=False, strict=False, artifacts=str(art), pairing="qr")
        r = o.Runner(args)
        r.root.mkdir(parents=True, exist_ok=True)
        return r

    def setUp(self):
        self.calls = []
        self.saved = (o.run_driver, o.DirLock, o.preflight, o.subprocess.Popen)
        test = self

        def run_driver(script, *args, log=None, timeout=0):
            test.calls.append((script, *args))
            if script == "android_emu.sh" and args[0] == "boot" and getattr(test, "android_fails", False):
                raise o.HarnessError("android_emu.sh boot libreta failed with 1")
            if script == "ios_sim.sh" and args[0] == "boot" and getattr(test, "ipad_hangs", False):
                raise o.HarnessError(f"ios_sim.sh boot libreta timed out after {timeout:g}s")

        class Lock:
            def __init__(self, *a, **k):
                pass

            def acquire(self):
                return True

            def release(self):
                pass

        class Proc:
            def __init__(self, *a, **k):
                pass

            def terminate(self):
                pass

            def poll(self):
                return 0

        o.run_driver, o.DirLock, o.subprocess.Popen = run_driver, Lock, Proc
        o.preflight = lambda app, roles, tools, local_network=True: dict(getattr(test, "preflight_blocked", {}))

    def tearDown(self):
        o.run_driver, o.DirLock, o.preflight, o.subprocess.Popen = self.saved

    def test_an_android_failure_blocks_android_only(self):
        self.android_fails = True
        with tempfile.TemporaryDirectory() as d:
            r = self.runner(Path(d), "mac-ipad,ipad-ipad,android-android", skip_build=False)
            blocked = {}
            with contextlib.redirect_stdout(io.StringIO()):
                r._prepare({"mac", "ipad", "ipad2", "android", "android2"}, blocked)
        self.assertEqual(set(blocked), {"android"})
        self.assertIn("preparation failed", blocked["android"])
        self.assertIn(("ios_sim.sh", "boot", "libreta", "iPad Air 11-inch (M3)"), self.calls)
        self.assertIn(("build.sh", "libreta", "mac"), self.calls)

    def test_a_hung_simulator_boot_blocks_the_ipad_only(self):
        self.ipad_hangs = True
        with tempfile.TemporaryDirectory() as d:
            r = self.runner(Path(d), "mac-ipad,android-android")
            blocked = {}
            with contextlib.redirect_stdout(io.StringIO()):
                r._prepare({"mac", "ipad", "android", "android2"}, blocked)
        self.assertEqual(set(blocked), {"ipad"})
        self.assertIn("timed out after 450s", blocked["ipad"])
        self.assertTrue(any(c[:2] == ("android_emu.sh", "boot") for c in self.calls))

    def test_two_emulators_both_boot_read_only(self):
        with tempfile.TemporaryDirectory() as d:
            r = self.runner(Path(d), "android-android")
            blocked = {}
            with contextlib.redirect_stdout(io.StringIO()):
                r._prepare({"android", "android2"}, blocked)
        boots = [c for c in self.calls if c[:2] == ("android_emu.sh", "boot")]
        self.assertEqual([c[-1] for c in boots], ["read-only", "read-only"])
        self.assertEqual(o.emulator_mode(1), "writable")

    def test_every_check_blocked_exits_non_zero(self):
        self.preflight_blocked = {"android": "the AVD libreta_e2e does not exist"}
        with tempfile.TemporaryDirectory() as d:
            r = self.runner(Path(d), "android-android")
            with contextlib.redirect_stdout(io.StringIO()) as out:
                code = r.run()
        self.assertEqual(code, 1)
        self.assertIn("every check is blocked", out.getvalue())


class DiskTests(unittest.TestCase):
    """Device logs filled the data volume mid-run once: runs are pruned, the free space is checked, and the log
    streams are info-level and gzipped when a side stops."""

    def test_prune_keeps_the_newest_runs_and_never_the_current_one(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            for name in ("20261201-000000", "20261202-000000", "20261203-000000", "20261204-000000"):
                (root / name / "libreta").mkdir(parents=True)
            current = root / "20261204-000000"
            removed = o.prune_runs(root, 2, current)
            self.assertEqual([p.name for p in removed], ["20261201-000000", "20261202-000000"])
            self.assertEqual(sorted(p.name for p in root.iterdir()), ["20261203-000000", "20261204-000000"])
            self.assertEqual(o.prune_runs(root, 0), [root / "20261203-000000", root / "20261204-000000"])

    def test_low_free_space_blocks_the_run(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(o.disk_blocker(Path(d) / "not" / "yet", 0))
            why = o.disk_blocker(Path(d) / "not" / "yet", 10 ** 9)
            self.assertIn("GB free", why)
            self.assertIn("e2e-clean", why)

    def test_real_run_with_a_full_disk_is_blocked_before_any_device(self):
        import argparse
        saved = (o.preflight, o.MIN_FREE_GB)
        o.preflight = lambda *a, **k: {}
        try:
            with tempfile.TemporaryDirectory() as d:
                args = argparse.Namespace(app="libreta", pairs="ipad-ipad", directions="ab", driver="real", inject=None,
                                          fail_step=None, base_port=47310, free_mb=None, step_timeout=5, lock_wait=0,
                                          skip_build=True, keep_devices=False, strict=False, artifacts=d, pairing="qr",
                                          keep_runs=10, min_free_gb=10 ** 9)
                r = o.Runner(args)
                seen = []
                r._prepare = lambda roles, blocked: seen.append(dict(blocked))  # prepares only unblocked platforms
                with contextlib.redirect_stdout(io.StringIO()) as out:
                    self.assertEqual(r.run(), 1)
                self.assertEqual(set(seen[0]), {"ipad"})
                self.assertIn("GB free", out.getvalue())
        finally:
            o.preflight, o.MIN_FREE_GB = saved

    def test_drivers_cancel_a_failed_offer_and_poll_the_ticked_row(self):
        """Fix-3: a failed folder offer left «Qué sincronizar» open, so the conflict's offer could not find its new
        document; and the Android tick read the row once right after the click. Both drivers cancel the draft on any
        failure inside the offer and poll the row until it reads selected."""
        kotlin = (o.E2E_DIR / "android" / "SyncE2EDriver.kt").read_text()
        offer = kotlin[kotlin.index("private fun offer("):kotlin.index("private fun cancelSelection(")]
        self.assertRegex(offer, r"catch \(e: Exception\) \{\s*cancelSelection\(\)\s*throw e")
        self.assertIn('"sync.selection.cancel"', kotlin)
        self.assertIn('a.optBoolean("reduce", false)', kotlin, "the Android driver implements reduce")
        tick = kotlin[kotlin.index("private fun tick("):kotlin.index("private fun isOn(")]
        self.assertIn("waitOn(tag, true, 5_000)", tick)
        swift = (o.E2E_DIR / "apple" / "SyncE2ESession.swift").read_text()
        offer = swift[swift.index("private func offer("):swift.index("private func offerOnOpenSelection(")]
        self.assertRegex(offer, r"catch \{(?s:.)*?selectionCancel(?s:.)*?throw error")

    def test_side_stop_gzips_the_device_log_at_info_level(self):
        for script in ("ios_sim.sh", "macos.sh"):
            text = (o.E2E_DIR / script).read_text()
            self.assertNotIn("--level debug", text, script)
            self.assertIn("stop_log_stream", text, script)
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "logs").mkdir()
            (d / "logs" / "device.log").write_text("line\n" * 1000)
            stream = subprocess.Popen(["sleep", "30"])
            (d / "logstream.pid").write_text(str(stream.pid))
            r = subprocess.run(["/bin/bash", "-c", f'. "{o.E2E_DIR}/common.sh"; stop_log_stream "$0" "$1"; '
                                f'stop_log_stream "$0" "$1"', str(d), str(d / "logs")], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIsNotNone(stream.wait(5), "the log stream was not stopped")
            self.assertFalse((d / "logs" / "device.log").exists())
            self.assertTrue((d / "logs" / "device.log.gz").exists())


class LocalNetworkTests(unittest.TestCase):
    """The Local Network preflight reads the NetworkExtension store (an NSKeyedArchiver plist)."""

    def store(self, d: str, rules: list[tuple[str, bool, bool]]) -> Path:
        import plistlib
        objects = ["$null"]
        for bundle, answered, deny in rules:
            objects.append(bundle)
            objects.append({"SigningIdentifier": plistlib.UID(len(objects) - 1), "MulticastPreferenceSet": answered,
                            "DenyMulticast": deny, "DenyAll": False})
        path = Path(d) / "ne.plist"
        path.write_bytes(plistlib.dumps({"$archiver": "NSKeyedArchiver", "$objects": objects, "$top": {}},
                                        fmt=plistlib.FMT_BINARY))
        return path

    def test_statuses(self):
        with tempfile.TemporaryDirectory() as d:
            p = self.store(d, [("dev.libreta.Libreta", True, True), ("dev.lienzo.Lienzo", False, True),
                               ("dev.libreta.LibretaPad", True, False)])
            self.assertEqual(o.local_network_status("dev.libreta.Libreta", p), "denied")
            self.assertEqual(o.local_network_status("dev.lienzo.Lienzo", p), "undetermined")
            self.assertEqual(o.local_network_status("dev.libreta.LibretaPad", p), "allowed")
            self.assertEqual(o.local_network_status("dev.other.App", p), "undetermined")
            self.assertEqual(o.local_network_status("dev.libreta.Libreta", Path(d) / "missing.plist"), "unknown")

    def test_blocker_explains_the_one_time_grant(self):
        app = o.APPS["lienzo"]
        self.assertEqual(app.mac_bundle, "dev.lienzo.Lienzo")
        self.assertIsNone(o.local_network_blocker(app, "allowed"))
        self.assertIsNone(o.local_network_blocker(app, "unknown"))
        why = o.local_network_blocker(app, "undetermined")
        self.assertIn("Privacy & Security → Local Network", why)
        self.assertIn("never granted", why)
        self.assertIn("was denied", o.local_network_blocker(app, "denied"))
        self.assertIn("make -C sync e2e-local-network OPEN=1", why)

    def test_local_network_command(self):
        import argparse
        import contextlib
        import io
        with tempfile.TemporaryDirectory() as d:
            opened = []
            p = self.store(d, [("dev.libreta.Libreta", True, True), ("dev.lienzo.Lienzo", True, False)])
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = o.cmd_local_network(argparse.Namespace(open=True), p, opened.append)
            self.assertEqual(code, 1)
            self.assertIn("dev.libreta.Libreta", out.getvalue())
            self.assertIn("denied", out.getvalue())
            self.assertIn("Turn on Libreta in System Settings", out.getvalue())
            self.assertEqual(opened, [o.LOCAL_NETWORK_PANE])
            p = self.store(d, [("dev.libreta.Libreta", True, False), ("dev.lienzo.Lienzo", True, False)])
            opened.clear()
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(o.cmd_local_network(argparse.Namespace(open=True), p, opened.append), 0)
            self.assertEqual(opened, [])


class DevToolsTests(unittest.TestCase):
    def test_status_lines(self):
        def status(out="", err="", code=0):
            return o.devtools_blocker(subprocess.CompletedProcess([], code, out, err))
        self.assertIsNone(status("Developer mode is currently enabled.\n"))
        self.assertIn("is disabled", status("Developer mode is currently disabled.\n"))
        with contextlib.redirect_stdout(io.StringIO()) as out:
            why = status(err="DevToolsSecurity[1]: [fatal] Failed to get right definition for: system.privilege.taskport.debug",
                         code=255)
        self.assertIsNone(why, "an unreadable status is not «disabled»")
        self.assertIn("could not be read", out.getvalue())
        self.assertIn("Failed to get right definition", out.getvalue())


class LockTests(unittest.TestCase):
    def test_acquire_wait_and_stale_takeover(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "x.lock"
            a = o.DirLock(path, owner=True, wait=0, poll=0.01)
            self.assertTrue(a.acquire())
            b = o.DirLock(path, owner=True, wait=0.05, poll=0.01)
            self.assertFalse(b.acquire(), "a live holder keeps the lock")
            a.release()
            self.assertTrue(b.acquire())
            b.release()
            # A holder that is gone (pid of an exited process) is stale and taken over.
            p = subprocess.Popen(["true"])
            p.wait()
            path.mkdir()
            (path / "owner").write_text(f"{p.pid} Thu Jan  1 00:00:00 1970\n")
            c = o.DirLock(path, owner=True, wait=0, poll=0.01)
            self.assertTrue(c.acquire())
            c.release()
            self.assertFalse(path.exists())


class InterruptTests(unittest.TestCase):
    def test_gui_lock_records_its_owner_and_never_takes_over_an_ownerless_lock(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "ui.lock"
            path.mkdir()  # another suite's bare `mkdir` lock
            os.utime(path, (0, 0))
            self.assertFalse(o.DirLock(path, owner=False, wait=0, poll=0.01, write_owner=True).acquire())
            path.rmdir()
            mine = o.DirLock(path, owner=False, wait=0, poll=0.01, write_owner=True)
            self.assertTrue(mine.acquire())
            self.assertTrue((path / "owner").read_text().startswith(f"{os.getpid()} "))
            mine.held = False  # an interrupted run that never released it, whose process is gone
            p = subprocess.Popen(["true"])
            p.wait()
            (path / "owner").write_text(f"{p.pid} Thu Jan  1 00:00:00 1970\n")
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertTrue(o.DirLock(path, owner=False, wait=0, poll=0.01, write_owner=True).acquire())
            shutil.rmtree(path)

    def test_kill_ends_the_driver_and_its_children(self):
        with tempfile.TemporaryDirectory() as d:
            script = Path(d) / "driver.sh"
            script.write_text("""#!/bin/bash
[ "$1" = stop ] && exit 0
sleep 300 &
echo $! > "$3/child.pid"
echo '{"ok": true}' > "$3/ready.json"
wait
""")
            script.chmod(0o755)
            side = o.ExchangeSide("mac", o.APPS["libreta"], o.SideNet("mac", 47400), Path(d) / "art", "A=mac",
                                  [str(script)], "test")
            try:
                side.start({})
                child = int((side.dir / "child.pid").read_text())
                side.kill()
                self.assertIsNotNone(side.proc.poll(), "the driver is gone")
                for _ in range(50):
                    try:
                        os.kill(child, 0)
                    except ProcessLookupError:
                        break
                    import time
                    time.sleep(0.1)
                else:
                    self.fail("the driver's child (xcodebuild, log stream) survived")
            finally:
                side.timeline.close()
                side.remove()

    def test_an_interrupted_run_reports_and_exits_130(self):
        art = Path(tempfile.mkdtemp(prefix="e2e-selftest-"))
        saved = o.Runner.run_pair
        o.Runner.run_pair = lambda self, p, d: (_ for _ in ()).throw(KeyboardInterrupt())
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                code = o.main(["--artifacts", str(art), "run", "--driver", "fake", "--app", "libreta", "--pairs", "mac-ipad"])
        finally:
            o.Runner.run_pair = saved
        self.assertEqual(code, 130)
        self.assertIn("interrupted", next(art.glob("*/libreta/summary.txt")).read_text())
        shutil.rmtree(art)


class SummaryTests(unittest.TestCase):
    """The summaries read the real schemas: checked through the apps' CLIs when they are built."""

    def cli(self, app):
        cli = o.APPS[app].cli
        if not cli.exists():
            self.skipTest(f"{cli} is not built")
        return cli

    def test_libreta_summary_on_a_real_library(self):
        cli = self.cli("libreta")
        with tempfile.TemporaryDirectory() as home:
            for args in (["new", "notebook", "N"], ["new", "text", "N", "hola"], ["new", "page", "N"]):
                subprocess.run([str(cli), *args, "--home", home], check=True, capture_output=True)
            s = o.libreta_summary(Path(home) / "libreta.sqlite", "N")
            self.assertEqual(s["pages"], 2)
            self.assertEqual([len(p) for p in s["elements"]], [1, 0])
            self.assertIn("N", o.library_titles(Path(home) / "libreta.sqlite", "libreta"))

    def test_lienzo_summary_on_a_real_library(self):
        cli = self.cli("lienzo")
        with tempfile.TemporaryDirectory() as home:
            for args in (["board", "new", "T"], ["add", "note", "T", "uno"], ["add", "note", "T", "dos"],
                         ["connect", "T#uno", "T#dos", "--label", "x"], ["board", "new", "C", "--parent", "T"]):
                subprocess.run([str(cli), *args, "--home", home, "--actor", "user"], check=True, capture_output=True)
            db = Path(home) / "lienzo.sqlite"
            s = o.lienzo_summary(db, "T")
            self.assertEqual(s["connections"], ["x"])
            self.assertEqual(s["children"], ["C"])
            self.assertEqual(o.lienzo_summary(db, "C")["parent"], "T")
            self.assertTrue(o.db_contains_text(db, "uno"))
            self.assertFalse(o.db_contains_text(db, "no está"))

    def test_scenario_operations_are_valid_cli_commands(self):
        """Every seed and edit the scenarios run on the Mac side is accepted by the real CLI, in order."""
        for app in ("libreta", "lienzo"):
            cli = self.cli(app)
            with tempfile.TemporaryDirectory() as home:
                s = o.seeds(app)
                ops = s["a"]["ops"] + s["b"]["ops"] + o.edits(app, "A", 1) + o.edits(app, "B", 2)
                ops += o.conflict_seed_ops(app) + o.conflict_ops(app, "A", 5) + o.conflict_ops(app, "B", 6)
                if app == "lienzo":
                    ops += [["board", "permission", "E2E Tesis", "confirm", "--actor", "user"],
                            ["add", "note", "E2E Tesis", "Propuesta del agente", "--actor", "claude"],
                            ["mv", "E2E Capítulo", "--parent", "E2E Archivo"]]
                env = dict(os.environ, LIENZO_ACTOR="user")
                for op in ops:
                    r = subprocess.run([str(cli), *op, "--home", home], capture_output=True, text=True, env=env)
                    self.assertEqual(r.returncode, 0, f"{app} {op}: {r.stderr}")
                db = Path(home) / o.APPS[app].db_name
                summary = o.summarize(app, db, s["shared"])
                self.assertIsNotNone(summary)
                if app == "libreta":
                    self.assertEqual(summary["pages"], 3)
                else:
                    self.assertEqual(o.lienzo_summary(db, "E2E Capítulo")["parent"], "E2E Archivo")
                    self.assertEqual(len(summary["connections"]), 2)
                    r = subprocess.run([str(cli), "batches", "--status", "pending", "--format", "json", "--home", home],
                                       capture_output=True, text=True, env=env)
                    self.assertEqual(len(json.loads(r.stdout)), 1, "the agent note waits for approval")
                    # trash_scenario: delete a child board, find it in «Papelera» by title, restore it by its ID.
                    t = o.TRASH_TITLE
                    for op in (["board", "new", t, "--parent", "E2E Tesis"], ["add", "note", t, "Nota para la papelera"],
                               ["board", "rm", t]):
                        r = subprocess.run([str(cli), *op, "--home", home], capture_output=True, text=True, env=env)
                        self.assertEqual(r.returncode, 0, f"{app} {op}: {r.stderr}")
                    self.assertIsNone(o.summarize(app, db, t))
                    local = o.trashed_board(db, t)
                    self.assertIsNotNone(local, "the deleted board is listed in the trash")
                    r = subprocess.run([str(cli), "trash", "restore", local, "--home", home], capture_output=True, text=True,
                                       env=env)
                    self.assertEqual(r.returncode, 0, r.stderr)
                    self.assertEqual(o.lienzo_summary(db, t)["texts"], ["Nota para la papelera"])
                    self.assertIsNone(o.trashed_board(db, t))

    def test_libreta_folder_scenario_operations_on_a_real_library(self):
        """libreta_folder_scenario's seed, move, delete and restore are valid CLI commands, and the placement and
        «Papelera» readers see their effect on a real library."""
        cli = self.cli("libreta")
        with tempfile.TemporaryDirectory() as home:
            db = Path(home) / "libreta.sqlite"
            names = [o.FOLDER, o.SUBFOLDER, o.PLACED]

            def do(*op):
                r = subprocess.run([str(cli), *op, "--home", home], capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, f"{op}: {r.stderr}")

            for op in (["new", "folder", o.FOLDER], ["new", "folder", o.SUBFOLDER, "--parent", o.FOLDER],
                       ["new", "notebook", o.PLACED, "--folder", o.SUBFOLDER], ["new", "text", o.PLACED, "Nota en la carpeta"]):
                do(*op)
            self.assertEqual(o.libreta_placement(db, names), {o.FOLDER: None, o.SUBFOLDER: o.FOLDER, o.PLACED: o.SUBFOLDER})
            self.assertEqual(o.libreta_summary(db, o.PLACED)["folder"], o.SUBFOLDER)
            do("mv", o.PLACED, "--folder", o.FOLDER)
            self.assertEqual(o.libreta_placement(db, names)[o.PLACED], o.FOLDER)
            do("rm", o.PLACED)
            self.assertIsNone(o.summarize("libreta", db, o.PLACED))
            self.assertTrue(o.trashed_notebook(db, o.PLACED))
            self.assertEqual(o.libreta_placement(db, names)[o.PLACED], "<absent>")
            do("restore", o.PLACED)
            self.assertFalse(o.trashed_notebook(db, o.PLACED))
            self.assertEqual(o.libreta_placement(db, names)[o.PLACED], o.FOLDER)

    def test_snapshot_reads_an_open_wal_database(self):
        with tempfile.TemporaryDirectory() as d:
            src = Path(d) / "a.sqlite"
            db = sqlite3.connect(src)
            db.execute("PRAGMA journal_mode=WAL")
            db.execute("CREATE TABLE t (x)")
            db.execute("INSERT INTO t VALUES (1)")
            db.commit()
            copy = o.snapshot_db(src, Path(d) / "out" / "b.sqlite")
            db.close()
            self.assertEqual(sqlite3.connect(copy).execute("SELECT x FROM t").fetchall(), [(1,)])


STAND_IN_DEVICE = r'''
import json, os, sys, time
cmd, app, xchg, logs = sys.argv[1:5]
if cmd != "session":
    sys.exit(0)
config = json.load(open(os.path.join(xchg, "config.json")))
def write(name, obj):
    tmp = os.path.join(xchg, name + ".tmp")
    json.dump(obj, open(tmp, "w"))
    os.replace(tmp, os.path.join(xchg, name))
write("ready.json", {"ok": True, "platform": "mac"})
seq = 1
while True:
    path = os.path.join(xchg, f"cmd-{seq}.json")
    while not os.path.exists(path):
        time.sleep(0.05)
    c = json.load(open(path))
    out = {"echo": c["args"], "port": config.get("port"), "home": config["home"]}
    ok = c["step"] != "boom"
    open(os.path.join(xchg, "shots", f"{seq}-{c['step']}.png"), "wb").write(b"png")
    extra = []
    if c["step"] == "offer":
        extra = [f"{seq}-offer-selection.png"]
        open(os.path.join(xchg, "shots", extra[0]), "wb").write(b"png")
    write(f"done-{seq}.json", {"seq": seq, "step": c["step"], "ok": ok, "out": out, "screenshots": extra,
                               "error": None if ok else "the button was not there", "screenshot": f"{seq}-{c['step']}.png"})
    if c["step"] == "quit":
        break
    seq += 1
'''


class ExchangeSideTests(unittest.TestCase):
    """The Mac/simulator file exchange against a stand-in for the step test (same files as SyncE2ESession)."""

    def test_steps_screenshots_failures_and_quit(self):
        with tempfile.TemporaryDirectory() as d:
            script = Path(d) / "device.py"
            script.write_text(STAND_IN_DEVICE)
            art = Path(d) / "art"
            net = o.SideNet("mac", 47400)
            side = o.ExchangeSide("mac", o.APPS["libreta"], net, art, "A=mac", ["python3", "-I", "-B", str(script)], "test")
            try:
                side.start({"port": 47400, "MOCHILA_SYNC_E2E": "1"})
                out = side.send("offer", {"peer": "ab" * 32, "title": "E2E Cuaderno"})
                self.assertEqual(out["echo"]["title"], "E2E Cuaderno")
                self.assertEqual(out["port"], 47400)
                self.assertTrue(out["home"].startswith("/private/tmp/mochila-e2e-test-mac-"))
                self.assertTrue((art / "steps" / "01-mac-offer.png").exists())
                self.assertTrue((art / "steps" / "01-mac-offer-selection.png").exists(), "mid-step screenshots are fetched")
                with self.assertRaises(o.HarnessError) as e:
                    side.send("boom")
                self.assertEqual((e.exception.step, e.exception.device), ("boom", "A=mac"))
                self.assertIn("the button was not there", str(e.exception))
            finally:
                side.stop()
                side.timeline.close()
                side.remove()
            self.assertEqual(side.proc.returncode, 0, "quit ends the session")
            log = (art / "steps.log").read_text()
            self.assertIn("boom FAILED", log)
            self.assertNotIn("abababab", log, "pins are redacted from the timeline")


class FakeScenarioTests(unittest.TestCase):
    def summary(self, art: Path, app: str) -> dict:
        return json.loads(next(art.glob(f"*/{app}/summary.json")).read_text())

    def test_libreta_all_pairs_both_directions(self):
        code, out, art = run("--app", "libreta")
        s = self.summary(art, "libreta")
        self.assertEqual(code, 0, out)
        self.assertEqual(s["counts"]["fail"], 0)
        self.assertTrue(s["complete"])
        names = {c["name"] for c in s["checks"]}
        for pair in o.PAIRS:
            for d in o.DIRECTIONS:
                self.assertIn(f"{pair}/{d} scenario", names)
                self.assertIn(f"{pair}/{d} repeat moves zero document bytes", names)
                r, other = ("B", "A") if d == "ab" else ("A", "B")
                self.assertIn(f"{pair}/{d} revoked by {r}: {r} unchanged after {other} edits", names)
                self.assertIn(f"{pair}/{d} revoked by {r}: {other} offers no «Sincronizar ahora»", names)
                self.assertIn(f"{pair}/{d} capacity shown before approval", names)
                self.assertIn(f"{pair}/{d} capacity shown before approval on B", names)
                self.assertIn(f"{pair}/{d} paused: an edit on A does not reach B", names)
                self.assertIn(f"{pair}/{d} paused: no sync session while paused", names)
                self.assertIn(f"{pair}/{d} resumed: «E2E Cuaderno» identical on both sides", names)
        checks = {c["name"]: c["status"] for c in s["checks"]}
        for pair, (x, y) in o.PAIRS.items():
            for d in o.DIRECTIONS:
                for side, role in (("A", x if d == "ab" else y), ("B", y if d == "ab" else x)):
                    for check in (f"«Revisar versiones» opens on {side}", f"{side}'s copy does not move until a choice is made",
                                  f"«Revisar versiones» listed on {side}", f"the review on {side} survives a restart",
                                  f"«Revisar versiones» listed after a restart on {side}"):
                        self.assertEqual(checks[f"{pair}/{d} offline conflict: {check}"], "pass", f"{pair}/{d} {check}")
                    # Every side restarts now, Android included (AdbSide._relaunch): nothing is reported skipped.
                    self.assertIsNone(checks.get(f"{pair}/{d} offline conflict: {side} restarts"), f"{pair}/{d} {side}")
                    label = "mi versión" if d == "ab" else "la otra versión"
                    for check in (f"review: {side} holds «{label}» chosen on A", f"review: no open review on {side}",
                                  f"review: {side} holds «{label}» chosen on A after a restart",
                                  f"review: no open review on {side} after a restart"):
                        self.assertEqual(checks[f"{pair}/{d} {check}"], "pass", f"{pair}/{d} {check}")
                self.assertEqual(checks[f"{pair}/{d} review: A applies «{label}»"], "pass")
                self.assertEqual(checks[f"{pair}/{d} review-resolved: «{o.CONFLICT_TITLE}» identical on both sides"], "pass")
        for pair, (x, y) in o.PAIRS.items():
            for d in o.DIRECTIONS:
                a_role = x if d == "ab" else y
                want = "skipped" if o.platform_of(a_role) == "android" else "pass"
                self.assertEqual(checks[f"{pair}/{d} big PDF: one stroke moves no PDF bytes"], want, f"{pair}/{d}")
        for pair in o.PAIRS:
            for d in o.DIRECTIONS:
                for check in ("folder-shared: folders and notebook placed as on A on A",
                              "folder-shared: folders and notebook placed as on A on B",
                              "folder-move: folders and notebook placed as on A on B",
                              f"folder-move: «{o.PLACED}» identical on both sides",
                              "deletion: the notebook left both libraries", "deletion: B keeps the notebook in «Papelera»",
                              "folder-restore: folders and notebook placed as on A on A",
                              f"folder-restore: «{o.PLACED}» identical on both sides", "restore: the notebook is back on A"):
                    self.assertEqual(checks[f"{pair}/{d} {check}"], "pass", f"{pair}/{d} {check}")
        shots = list(art.glob("*/libreta/mac-android/ba/steps/*-android-showQR.png"))
        self.assertTrue(shots, "a screenshot per step")
        self.assertTrue(list(art.glob("*/libreta/mac-android/ab/steps/*-android-accept-selection.png")),
                        "«Qué sincronizar» is captured on B before approving")
        for pair in o.PAIRS:
            for d in o.DIRECTIONS:
                # Carlos 2026-12-17: one proposer after pairing; the scanner waits for the QR side's selection.
                self.assertEqual(checks[f"{pair}/{d} paired: the device that showed the QR proposes, the scanner waits"], "pass")
                self.assertEqual(checks[f"{pair}/{d} paired: exactly one side chooses what to sync, the other waits"], "pass")
        self.assertTrue(list(art.glob("*/libreta/mac-android/ab/steps/*-awaiting.png")), "the waiting screen is captured")
        for pair in ("mac-ipad", "ipad-ipad"):
            timeline = next(art.glob(f"*/libreta/{pair}/ab/steps.log")).read_text()
            self.assertIn("showQR", timeline, "Bonjour pairs pair through QR too")
            self.assertNotIn("startCode", timeline, "QR stays the harness default")
        shutil.rmtree(art)

    def test_code_pairing_pairs_the_bonjour_sides(self):
        """Carlos, 2026-12-17: code (SAS) pairing is on in the apps, so the fake Apple sides pair by code too."""
        code, out, art = run("--app", "libreta", "--pairs", "mac-ipad", "--directions", "ab", "--pairing", "code")
        self.assertEqual(code, 0, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["mac-ipad/ab paired: exactly one side chooses what to sync, the other waits"], "pass")
        timeline = next(art.glob("*/libreta/mac-ipad/ab/steps.log")).read_text()
        self.assertIn("startCode", timeline)
        self.assertNotIn("showQR", timeline)
        shutil.rmtree(art)

    def test_lienzo_all_pairs_with_move_and_pending_batch(self):
        code, out, art = run("--app", "lienzo")
        s = self.summary(art, "lienzo")
        self.assertEqual(code, 0, out)
        names = {c["name"]: c["status"] for c in s["checks"]}
        self.assertEqual(names["mac-android/ab pending agent batch not propagated"], "pass")
        self.assertEqual(names["mac-android/ba pending agent batch"], "skipped")
        for pair in o.PAIRS:
            for d in o.DIRECTIONS:
                self.assertEqual(names[f"{pair}/{d} scope exit: destination title absent from B's database"], "pass")
                self.assertEqual(names[f"{pair}/{d} scope exit: B keeps the detached child"], "pass")
                b = o.PAIRS[pair][1 if d == "ab" else 0]
                if o.platform_of(b) == "android":
                    self.assertEqual(names[f"{pair}/{d} scope exit: B shows the notice"], "skipped")
                else:
                    self.assertEqual(names[f"{pair}/{d} scope exit: B shows the «Fuera de la selección» notice"], "pass")
                for check in ("deletion: the board left both libraries", "deletion: B keeps the board in «Papelera»",
                              f"trash-restore: «{o.TRASH_TITLE}» identical on both sides",
                              "restore: the board is back on A with its card"):
                    self.assertEqual(names[f"{pair}/{d} {check}"], "pass", f"{pair}/{d} {check}")
        shutil.rmtree(art)

    def test_a_remote_deletion_that_skips_the_trash_fails_and_restore_is_not_attempted(self):
        original = o.FakeDevice.receive_delete

        def drop(self, title):  # the receiver deletes the board outright: nothing left in «Papelera»
            db = self.db()
            db.execute("DELETE FROM boards WHERE title = ?", (title,))
            db.commit()
            db.close()
            return 1

        o.FakeDevice.receive_delete = drop
        try:
            code, out, art = run("--app", "lienzo", "--pairs", "ipad-ipad", "--directions", "ab")
        finally:
            o.FakeDevice.receive_delete = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "lienzo")["checks"]}
        self.assertEqual(checks["ipad-ipad/ab deletion: the board left both libraries"], "pass")
        self.assertEqual(checks["ipad-ipad/ab deletion: B keeps the board in «Papelera»"], "fail")
        self.assertNotIn("ipad-ipad/ab restore: the board is back on A with its card", checks)
        self.assertEqual(checks["ipad-ipad/ab revoked by B: B unchanged after A edits"], "pass", "later checks still run")
        shutil.rmtree(art)

    def test_wrong_pin_is_an_expected_failure_with_a_report(self):
        code, out, art = run("--app", "libreta", "--pairs", "mac-android", "--inject", "wrong-pin")
        self.assertEqual(code, 0, out)
        failure = next(art.glob("*/libreta/mac-android/ab/failure.txt")).read_text()
        self.assertIn("EXPECTED FAILURE: step injectQR on B=android", failure)
        self.assertIn("UNAUTHORIZED", failure)
        shutil.rmtree(art)

    def test_a_failing_step_names_the_step_and_device(self):
        code, out, art = run("--app", "libreta", "--pairs", "ipad-android", "--directions", "ab", "--fail-step", "syncNow@B")
        self.assertEqual(code, 1)
        failure = next(art.glob("*/libreta/ipad-android/ab/failure.txt")).read_text()
        self.assertIn("FAILURE: step syncNow on B=android", failure)
        txt = next(art.glob("*/libreta/summary.txt")).read_text()
        self.assertIn("ipad-android/ab scenario [step syncNow on B=android]", txt)
        timeline = next(art.glob("*/libreta/ipad-android/ab/steps.log")).read_text()
        self.assertIn("syncNow FAILED", timeline)
        self.assertNotIn("mochila-sync:1?", timeline, "QR payloads are redacted from the timeline")
        shutil.rmtree(art)

    def test_a_failed_verification_does_not_stop_the_later_checks(self):
        original = o.libreta_summary

        def diverging(db_path, title):
            s = original(db_path, title)
            if s and "edit-on-a" in str(db_path) and Path(db_path).stem == "android":
                s = dict(s, pages=s["pages"] + 1)
            return s

        o.libreta_summary = diverging
        try:
            code, out, art = run("--app", "libreta", "--pairs", "ipad-android", "--directions", "ab")
        finally:
            o.libreta_summary = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["ipad-android/ab edit-on-a: «E2E Cuaderno» identical on both sides"], "fail")
        self.assertEqual(checks["ipad-android/ab edit-on-b: «E2E Cuaderno» identical on both sides"], "pass")
        self.assertEqual(checks["ipad-android/ab revoked by B: B unchanged after A edits"], "pass")
        self.assertEqual(checks["ipad-android/ab scenario"], "fail")
        self.assertIn("FAILURE: step edit-on-a", next(art.glob("*/libreta/ipad-android/ab/failure.txt")).read_text())
        shutil.rmtree(art)

    def test_free_space_override_is_shown_and_low_space_blocks_approval(self):
        code, out, art = run("--app", "libreta", "--pairs", "mac-android", "--directions", "ab", "--free-mb", "7")
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(code, 0, out)
        self.assertEqual(checks["mac-android/ab free space override shown (7 MB)"], "pass")
        shutil.rmtree(art)
        code, out, art = run("--app", "libreta", "--pairs", "mac-android", "--directions", "ab", "--free-mb", "1")
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(code, 0, out)
        self.assertEqual(checks["mac-android/ab low space blocks approval («Sin espacio»)"], "pass")
        self.assertNotIn("mac-android/ab first-sync: «E2E Cuaderno» identical on both sides", checks)
        shutil.rmtree(art)

    def test_a_blocked_big_pdf_is_reduced_and_the_direction_goes_on(self):
        """--free-mb fits the shared notebook but not the big PDF: the blocked offer is the expected outcome, unticking
        the PDF allows approval again, the draft is cancelled and the later scenarios (conflict) still run."""
        code, out, art = run("--app", "libreta", "--pairs", "mac-ipad", "--directions", "ab", "--free-mb", "3")
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(code, 0, out)
        self.assertEqual(checks["mac-ipad/ab big PDF: low space blocks approval («Sin espacio»)"], "pass")
        self.assertEqual(checks["mac-ipad/ab big PDF: reducing the selection allows approval again"], "pass")
        self.assertEqual(checks["mac-ipad/ab big PDF: one stroke moves no PDF bytes"], "skipped")
        self.assertEqual(checks["mac-ipad/ab offline conflict: «Revisar versiones» opens on A"], "pass")
        timeline = next(art.glob("*/libreta/mac-ipad/ab/steps.log")).read_text()
        self.assertIn('"reduce": true', timeline)
        shutil.rmtree(art)

    def test_the_low_space_preset_runs_block_and_reduce(self):
        """`make -C sync e2e-low-space` (LOW_SPACE_FLAGS in sync/Makefile): the shared notebook fits, the big PDF does
        not, so the block and the reduce-and-retry checks both run instead of passing the PDF through."""
        makefile = (o.SYNC_DIR / "Makefile").read_text()
        flags = next(l for l in makefile.splitlines() if l.startswith("LOW_SPACE_FLAGS")).split("=", 1)[1].split()
        code, out, art = run("--app", "libreta", "--pairs", "ipad-ipad", "--directions", "ab", *flags)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(code, 0, out)
        self.assertEqual(checks["ipad-ipad/ab capacity shown before approval"], "pass")
        self.assertEqual(checks["ipad-ipad/ab big PDF: low space blocks approval («Sin espacio»)"], "pass")
        self.assertEqual(checks["ipad-ipad/ab big PDF: reducing the selection allows approval again"], "pass")
        shutil.rmtree(art)

    def test_a_shared_sync_identity_stops_the_pair_with_its_reason(self):
        original = o.FakeWorld.identity
        o.FakeWorld.identity = lambda self, role: "android" if role.startswith("android") else role
        try:
            code, out, art = run("--app", "libreta", "--pairs", "android-android", "--directions", "ab")
        finally:
            o.FakeWorld.identity = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["android-android/ab paired: the two sides have different sync identities"], "fail")
        self.assertIn("same pin", next(art.glob("*/libreta/android-android/ab/failure.txt")).read_text())
        shutil.rmtree(art)

    def test_a_blocked_approval_on_b_is_reported_not_passed(self):
        """B's accept answers `blocked` («Sin espacio» on the approving side): without --free-mb that is a failure at
        step accept, and nothing after it (first sync) is reported as if approval had happened."""
        o.FakeWorld.accept_blocked = True
        try:
            code, out, art = run("--app", "libreta", "--pairs", "ipad-ipad", "--directions", "ab")
        finally:
            o.FakeWorld.accept_blocked = False
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c for c in self.summary(art, "libreta")["checks"]}
        blocked = checks["ipad-ipad/ab low space blocks approval («Sin espacio») on B"]
        self.assertEqual((blocked["status"], blocked["step"], blocked["device"]), ("fail", "accept", "B=ipad2"))
        self.assertEqual(checks["ipad-ipad/ab capacity shown before approval on B"]["status"], "pass")
        self.assertNotIn("ipad-ipad/ab first-sync: «E2E Cuaderno» identical on both sides", checks)
        shutil.rmtree(art)

    def test_a_divergence_without_a_review_fails_the_offline_conflict(self):
        """An engine that lets one side's offline edit overwrite the other's (no «Revisar versiones») fails the
        conflict checks; the later revoke checks still run."""
        o.FakeWorld.opens_reviews = False
        try:
            code, out, art = run("--app", "lienzo", "--pairs", "mac-ipad", "--directions", "ab")
        finally:
            o.FakeWorld.opens_reviews = True
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "lienzo")["checks"]}
        self.assertEqual(checks["mac-ipad/ab offline conflict: «Revisar versiones» opens on A"], "fail")
        self.assertEqual(checks["mac-ipad/ab offline conflict: the review on B survives a restart"], "fail")
        self.assertEqual(checks["mac-ipad/ab offline conflict: A's copy does not move until a choice is made"], "fail")
        self.assertEqual(checks["mac-ipad/ab revoked by B: B unchanged after A edits"], "pass")
        shutil.rmtree(art)

    def test_a_decision_that_never_reaches_the_other_review_fails_and_revoke_still_runs(self):
        """«Aplicar decisión» on A must close B's review once the chosen version arrives; an engine that leaves B's
        review open (relay of the decision broken) fails the review checks for B only."""
        o.FakeWorld.closes_remote_reviews = False
        try:
            code, out, art = run("--app", "libreta", "--pairs", "ipad-ipad", "--directions", "ab")
        finally:
            o.FakeWorld.closes_remote_reviews = True
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["ipad-ipad/ab review: A applies «mi versión»"], "pass")
        self.assertEqual(checks["ipad-ipad/ab review: no open review on A"], "pass")
        self.assertEqual(checks["ipad-ipad/ab review: no open review on B"], "fail")
        self.assertEqual(checks["ipad-ipad/ab review: B holds «mi versión» chosen on A"], "fail")
        self.assertEqual(checks["ipad-ipad/ab revoked by B: B unchanged after A edits"], "pass")
        self.assertTrue(list(art.glob("*/libreta/ipad-ipad/ab/steps/*-ipad-resolve.png")), "the decision is captured")
        shutil.rmtree(art)

    def test_a_folder_share_that_never_settles_is_soft_and_the_conflict_still_runs(self):
        """Seen on ipad-ipad at 3c4479f: after a nested folder is shared the round never reaches «Al día». That is
        recorded as a failed folder check; the offline conflict, the decision and the revocation still report."""
        original = o.FakeSide._step_waitUpToDate
        calls = {"n": 0}

        def wait(side, a, t):
            if any(r for r in side.dev.grants.values() if o.FOLDER in r) and not calls["n"]:
                calls["n"] += 1
                raise o.HarnessError("still «Cambios pendientes» after 180 s")
            return original(side, a, t)

        o.FakeSide._step_waitUpToDate = wait
        try:
            code, out, art = run("--app", "libreta", "--pairs", "ipad-ipad", "--directions", "ab")
        finally:
            o.FakeSide._step_waitUpToDate = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["ipad-ipad/ab folders: shared, moved, deleted and restored on both sides"], "fail")
        self.assertEqual(checks["ipad-ipad/ab offline conflict: «Revisar versiones» opens on A"], "pass")
        self.assertEqual(checks["ipad-ipad/ab revoked by B: B unchanged after A edits"], "pass")
        shutil.rmtree(art)

    def test_a_received_notebook_that_loses_its_folder_fails_placement(self):
        """A receiver that drops a notebook's folder (lands it at the root although the folder is shared) passes the
        content checks of older harness versions; the placement checks catch it."""
        original = o.FakeDevice._placed
        o.FakeDevice._placed = lambda self, db, parent, visible, current: current
        try:
            code, out, art = run("--app", "libreta", "--pairs", "ipad-ipad", "--directions", "ab")
        finally:
            o.FakeDevice._placed = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["ipad-ipad/ab folder-shared: folders and notebook placed as on A on A"], "pass")
        self.assertEqual(checks["ipad-ipad/ab folder-shared: folders and notebook placed as on A on B"], "fail")
        self.assertEqual(checks["ipad-ipad/ab folder-shared: «E2E Ubicado» identical on both sides"], "fail")
        self.assertEqual(checks["ipad-ipad/ab revoked by B: B unchanged after A edits"], "pass")
        shutil.rmtree(art)

    def test_the_mac_side_gets_a_fake_device_name(self):
        """Peers show and log the Mac's device name; the harness passes «Mac de prueba» (MOCHILA_SYNC_DEVICE_NAME) so
        no artifact carries the real computer name. Other sides keep their own generic names."""
        seen = {}
        original = o.FakeSide.start

        def start(side, config):
            seen[side.role] = dict(config)
            original(side, config)

        o.FakeSide.start = start
        try:
            code, out, art = run("--app", "lienzo", "--pairs", "mac-android", "--directions", "ab")
        finally:
            o.FakeSide.start = original
        self.assertEqual(code, 0, out)
        self.assertEqual(seen["mac"].get("deviceName"), "Mac de prueba")
        self.assertNotIn("deviceName", seen["android"])
        shutil.rmtree(art)

    def test_chain_relays_a_to_c_and_back_through_b(self):
        """--pairs chain-ipad-ipad-mac: A–B and B–C paired (never A–C), A's document reaches C under B's own grant and
        C's edit reaches A through B, for both apps."""
        for app in ("libreta", "lienzo"):
            code, out, art = run("--app", app, "--pairs", "chain-ipad-ipad-mac")
            self.assertEqual(code, 0, out)
            checks = {c["name"]: c["status"] for c in self.summary(art, app)["checks"]}
            name = "chain-ipad-ipad-mac"
            for check in ("ab chain: A offers to B", "bc paired: each side lists exactly one new device",
                          "bc chain: B offers A's document to C", "ab chain: A and C never paired",
                          f"ab chain: C's edit of «{o.seeds(app)['shared']}» reached A through B", "abc scenario"):
                self.assertEqual(checks[f"{name}/{check}"], "pass", f"{app} {check}")
            self.assertFalse(any(n.startswith(f"{name}/ba") for n in checks), "a chain runs once, not per direction")
            shutil.rmtree(art)

    def test_a_middle_device_that_does_not_relay_fails_the_chain(self):
        original = o.FakeDevice.import_doc

        def import_doc(self, title, doc, visible):
            if self.role == "ipad" and "desde C" in json.dumps(doc, ensure_ascii=False, default=repr):
                return 0  # A never takes what C wrote
            return original(self, title, doc, visible)

        o.FakeDevice.import_doc = import_doc
        try:
            code, out, art = run("--app", "libreta", "--pairs", "chain-ipad-ipad-mac")
        finally:
            o.FakeDevice.import_doc = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c["status"] for c in self.summary(art, "libreta")["checks"]}
        self.assertEqual(checks["chain-ipad-ipad-mac/ab chain: C's edit of «E2E Cuaderno» reached A through B"], "fail")
        self.assertEqual(checks["chain-ipad-ipad-mac/bc chain-c-to-b: «E2E Cuaderno» identical on both sides"], "pass")
        shutil.rmtree(art)

    def test_unknown_pairs_name_the_chains(self):
        with self.assertRaises(SystemExit) as e:
            run("--app", "libreta", "--pairs", "chain-nope")
        self.assertIn("chain-ipad-ipad-mac", str(e.exception))

    def test_the_summary_is_written_after_every_pair_and_marks_an_aborted_run(self):
        original = o.scenario
        seen = []

        def scenario(ctx):
            if ctx.direction == "ba":
                summary = json.loads(next(Path(ctx.report.root).glob("summary.json")).read_text())
                seen.append(summary)
                raise RuntimeError("harness bug")
            original(ctx)

        o.scenario = scenario
        art = Path(tempfile.mkdtemp(prefix="e2e-selftest-"))
        try:
            with self.assertRaises(RuntimeError), contextlib.redirect_stdout(io.StringIO()):
                o.main(["--artifacts", str(art), "run", "--driver", "fake", "--step-timeout", "5", "--app", "libreta",
                        "--pairs", "ipad-ipad"])
        finally:
            o.scenario = original
        self.assertFalse(seen[0]["complete"])
        self.assertIn("ipad-ipad/ab scenario", {c["name"] for c in seen[0]["checks"]}, "written before the next pair")
        root = next(art.glob("*/libreta"))
        final = json.loads((root / "summary.json").read_text())
        self.assertFalse(final["complete"])
        self.assertIn("aborted: RuntimeError: harness bug", {c["detail"] for c in final["checks"]})
        self.assertIn("PARTIAL", (root / "summary.txt").read_text())
        shutil.rmtree(art)

    def test_a_stroke_that_resends_the_pdf_fails_the_big_pdf_check(self):
        original = o.FakeDevice.import_doc

        def forgetful(self, title, doc, visible):
            self.assets.clear()  # as if the receiver had to fetch the PDF again for every revision
            return original(self, title, doc, visible)

        o.FakeDevice.import_doc = forgetful
        try:
            code, out, art = run("--app", "libreta", "--pairs", "mac-ipad", "--directions", "ab")
        finally:
            o.FakeDevice.import_doc = original
        self.assertEqual(code, 1, out)
        checks = {c["name"]: c for c in self.summary(art, "libreta")["checks"]}
        check = checks["mac-ipad/ab big PDF: one stroke moves no PDF bytes"]
        self.assertEqual((check["status"], check["step"]), ("fail", "big-pdf-stroke"))
        self.assertIn("bytes for one stroke on a 1000000-byte PDF", check["detail"])
        shutil.rmtree(art)

    def test_without_the_peer_endpoint_hint_the_qr_side_cannot_reach_an_emulator(self):
        """No discovery crosses the emulator NAT: the side that showed the QR reaches the scanner only through the
        Debug peer endpoint the runner passes (`peerEndpoint`)."""
        original = o.FakeSide.start

        def start(self, config):
            config = dict(config)
            config.pop("peerEndpoint", None)
            original(self, config)

        o.FakeSide.start = start
        try:
            code, out, art = run("--app", "libreta", "--pairs", "android-android", "--directions", "ab")
        finally:
            o.FakeSide.start = original
        self.assertEqual(code, 1, out)
        self.assertIn("the paired device is unreachable", next(art.glob("*/libreta/android-android/ab/failure.txt")).read_text())
        shutil.rmtree(art)

    def test_list_and_clean(self):
        art = Path(tempfile.mkdtemp(prefix="e2e-selftest-"))
        (art / "20260101-000000" / "libreta").mkdir(parents=True)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(o.main(["--artifacts", str(art), "list"]), 0)
            self.assertEqual(o.main(["--artifacts", str(art), "clean"]), 0)
        self.assertIn("android-android", out.getvalue())
        self.assertFalse((art / "20260101-000000").exists())
        shutil.rmtree(art)


class AndroidDriverSourceTests(unittest.TestCase):
    """The Android step driver (compiled only into the apps' androidTest APKs; `./gradlew :app:compileDebugAndroidTestKotlin`
    builds it)."""

    DRIVER = o.E2E_DIR / "android" / "SyncE2EDriver.kt"

    def body(self, text: str, signature: str) -> str:
        start = text.index(signature)
        end = text.find("\n    private fun ", start + len(signature))
        return text[start:end]

    def test_sync_now_tolerates_the_auto_round_on_resume(self):
        # Lienzo android-android/ab step 29: the auto round on resume recomposed the status screen and «Sincronizar
        # ahora» left the tree between finding it and clicking it.
        text = self.DRIVER.read_text()
        step = text[text.index('"syncNow" -> {'):text.index('"waitUpToDate" -> {')]
        self.assertIn("syncNowOnScreen(p)", step)
        self.assertNotIn('press("sync.now")', step)
        self.assertLess(step.index("markBaseline(p)"), step.index("syncNowOnScreen(p)"))
        tolerant = self.body(text, "private fun syncNowOnScreen(")
        self.assertIn("repeat(SYNC_NOW_ATTEMPTS)", tolerant)
        self.assertIn("runCatching { press(\"sync.now\"", tolerant)
        self.assertLess(tolerant.index("roundRunning(p)"), tolerant.index('press("sync.now"'), "a running round counts")
        running = self.body(text, "private fun roundRunning(")
        self.assertIn('exists("sync.progress")', running)
        self.assertIn("Status.Syncing", running)
        self.assertRegex(text, r"const val SYNC_NOW_ATTEMPTS = 3\b")


class AppleStepSourceTests(unittest.TestCase):
    """The Apple step session (compiled only into the apps' UI test bundles) and the Debug QR hook field."""

    SESSION = o.E2E_DIR / "apple" / "SyncE2ESession.swift"
    SCREEN = o.SYNC_DIR / "Sources" / "MochilaSyncUI" / "SyncScreen.swift"

    def body(self, text: str, signature: str) -> str:
        start = text.index(signature)
        end = text.find("\n    private func ", start + len(signature))
        return text[start:end]

    def test_accept_reads_capacity_screenshots_and_waits_for_an_active_grant(self):
        accept = self.body(self.SESSION.read_text(), "private func accept(")
        for needle in ("selectionCapacity()", 'snap("selection")', '"blocked": true', "Guardar sin sincronizar",
                       "statusProposal", "selectionWaiting"):
            self.assertIn(needle, accept)
        self.assertLess(accept.index('snap("selection")'), accept.index("saveSelection()"), "screenshot before approving")

    def test_inject_reads_the_field_back_before_using_it(self):
        inject = self.body(self.SESSION.read_text(), "private func injectQR(")
        self.assertIn("typed == payload", inject)
        self.assertLess(inject.index("typed == payload"), inject.index("e2eQRSubmit"))

    def test_qr_hook_field_has_no_autocorrection_or_smart_punctuation(self):
        text = self.SCREEN.read_text()
        start = text.index('TextField("QR escaneado (prueba)"')
        field = text[start:text.index("e2eQRInput", start)]
        for needle in (".autocorrectionDisabled()", ".textInputAutocapitalization(.never)", ".keyboardType(.URL)"):
            self.assertIn(needle, field)

    @unittest.skipUnless(shutil.which("xcrun") and shutil.which("xcode-select"), "Xcode is not installed")
    def test_session_typechecks_for_macos_and_the_ipad_simulator(self):
        dev = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True).stdout.strip()
        for sdk, target, plat in (("macosx", "arm64-apple-macos14.0", "MacOSX"),
                                  ("iphonesimulator", "arm64-apple-ios17.0-simulator", "iPhoneSimulator")):
            fw = f"{dev}/Platforms/{plat}.platform/Developer/Library/Frameworks"
            lib = f"{dev}/Platforms/{plat}.platform/Developer/usr/lib"
            r = subprocess.run(["xcrun", "--sdk", sdk, "swiftc", "-typecheck", "-target", target, "-F", fw, "-I", lib,
                                str(self.SESSION), str(o.SYNC_DIR / "Sources/MochilaSyncUI/SyncAccessibilityID.swift")],
                               capture_output=True, text=True, timeout=300)
            self.assertEqual(r.returncode, 0, f"{sdk}: {r.stderr[-2000:]}")


if __name__ == "__main__":
    unittest.main()
