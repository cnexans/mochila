#!/usr/bin/env python3
"""Same-network simulator harness for personal-device sync (M18 Libreta, M24 Lienzo).

    python3 -I sync/e2e/orchestrator.py run  --app libreta --pairs mac-ipad,ipad-android [--driver real|fake]
    python3 -I sync/e2e/orchestrator.py list
    python3 -I sync/e2e/orchestrator.py clean [--keep N]

Real Debug builds of the apps run on this Mac (macOS app, iPad simulators, Android emulators) with throwaway
libraries. For every pair and both directions the orchestrator boots the devices, starts one long-running step UI test
per side (XCUITest `SyncE2ESteps/test_session`, instrumentation `SyncE2ESteps#session`), and drives the scenario by
writing step commands that the device side executes and answers (file exchange, see README.md «Step protocol»). After
each sync the libraries are copied out and compared logically. Every step leaves a screenshot; device logs and the
redacted sync diagnostics are kept under sync/e2e-artifacts/<time>/<app>/<pair>/<direction>/.

`--driver fake` runs the same scenarios against an in-process fake world (no devices, no builds): it is how the
orchestrator, the bridging plan, the verification and the failure report are tested (tests/test_orchestrator.py).

Test-environment substitutes (never product behavior): the QR payload is read through accessibility and injected
instead of scanned; the QR endpoint is rewritten for emulator NAT (pin, challenge and expiry unchanged); listener
ports are fixed and emulators are bridged with `adb forward` and 10.0.2.2; free space can be overridden.
"""
from __future__ import annotations

import argparse
import base64
import concurrent.futures
import dataclasses
import datetime as _dt
import hashlib
import json
import os
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Callable

E2E_DIR = Path(__file__).resolve().parent
SYNC_DIR = E2E_DIR.parent
REPO = SYNC_DIR.parent
DEFAULT_ARTIFACTS = SYNC_DIR / "e2e-artifacts"
GUI_LOCK = Path("/private/tmp/lienzo-ui.lock")
# The sandboxed macOS UI test runner may only touch /private/tmp: exchange directories and libraries live there.
EXCHANGE_ROOT = Path("/private/tmp")
FORBIDDEN_SERIALS = {"emulator-5554"}  # the user's emulator (lecturas_e2e); never touched.
MIN_FREE_GB = 5.0  # below this the real run is blocked (device logs and xcresults fill the volume mid-run)
DEFAULT_KEEP_RUNS = 10  # e2e-artifacts keeps the newest runs only (--keep-runs; 0 keeps every run)
# ios_sim.sh boot bounds `simctl boot` (150 s) and `simctl bootstatus` (240 s) with perl alarms; the driver timeout
# stays above their sum so the script reports its own reason first.
IOS_BOOT_TIMEOUT = 450
ADB_TIMEOUT = 90.0  # seconds for one adb call (run-as, exec-out, forward); a silent emulator fails the direction

# ---------------------------------------------------------------------------------------------------------------------
# Apps, pairs, platforms

PAIRS: dict[str, tuple[str, str]] = {
    "mac-ipad": ("mac", "ipad"),
    "ipad-ipad": ("ipad", "ipad2"),
    "mac-android": ("mac", "android"),
    "ipad-android": ("ipad", "android"),
    "android-android": ("android", "android2"),
}
DIRECTIONS = ("ab", "ba")
# Opt-in relay runs (not in the default --pairs): A↔B and B↔C are paired, A and C never are. A's document reaches C
# through B's own grant, and an edit on C reaches A through B (PRD «A → B → C then C → A», MANUAL-DEVICE-TESTS 10).
# Only Bonjour sides for now: the third device needs no bridge.
CHAINS: dict[str, tuple[str, str, str]] = {
    "chain-ipad-ipad-mac": ("ipad", "ipad2", "mac"),
}


def roles_of(name: str) -> tuple[str, ...]:
    return CHAINS.get(name) or PAIRS[name]


def platform_of(role: str) -> str:
    return role.rstrip("0123456789")


@dataclasses.dataclass(frozen=True)
class AppSpec:
    name: str
    title: str
    home_env: str
    db_name: str
    android_package: str
    avd: str
    emu_ports: tuple[int, int]
    ipad_sims: tuple[str, str] = ("iPad Pro 11-inch (M5)", "iPad Air 11-inch (M3)")

    @property
    def mac_bundle(self) -> str:
        return f"dev.{self.name}.{self.title}"

    @property
    def app_dir(self) -> Path:
        return REPO / self.name

    @property
    def android_lock(self) -> Path:
        return Path(f"/private/tmp/{self.name}-android.lock")

    @property
    def cli(self) -> Path:
        return self.app_dir / ".build" / "debug" / self.name


APPS = {
    "libreta": AppSpec("libreta", "Libreta", "LIBRETA_HOME", "libreta.sqlite", "dev.libreta.app", "libreta_e2e", (5584, 5590)),
    "lienzo": AppSpec("lienzo", "Lienzo", "LIENZO_HOME", "lienzo.sqlite", "dev.lienzo.app", "lienzo_e2e", (5580, 5582)),
}

# ---------------------------------------------------------------------------------------------------------------------
# QR payloads (WIRE.md «Pairing»): mochila-sync:1?app=…&ep=…&fp=…&ch=…&exp=…

QR_RE = re.compile(r"^mochila-sync:1\?app=([a-z][a-z0-9-]*)&ep=([^&]+)&fp=([0-9a-f]{64})&ch=([A-Za-z0-9_-]{43})"
                   r"&exp=(0|[1-9][0-9]*)$")


class HarnessError(Exception):
    """A failure of the harness itself or of a step; `device` names the side it happened on."""

    def __init__(self, message: str, device: str | None = None, step: str | None = None):
        super().__init__(message)
        self.device = device
        self.step = step


def parse_qr(uri: str) -> dict:
    m = QR_RE.match(uri.strip())
    if not m:
        raise HarnessError("not a mochila-sync QR payload")
    eps = [parse_endpoint(ep) for ep in m.group(2).split(",")]
    return {"app": m.group(1), "endpoints": eps, "pin": m.group(3), "challenge": m.group(4), "expires": int(m.group(5))}


def parse_endpoint(text: str) -> tuple[str, int]:
    host, _, port = text.rpartition(":")
    return host.strip("[]"), int(port)


def format_endpoint(host: str, port: int) -> str:
    return f"[{host}]:{port}" if ":" in host else f"{host}:{port}"


def rewrite_qr(uri: str, endpoint: tuple[str, int] | None, pin: str | None = None) -> str:
    """The QR with its `ep` replaced by `endpoint` (emulator NAT); the pin, challenge and expiry are kept unless `pin`
    is given (deliberate wrong-pin failure injection)."""
    q = parse_qr(uri)
    ep = format_endpoint(*endpoint) if endpoint else ",".join(format_endpoint(h, p) for h, p in q["endpoints"])
    return f"mochila-sync:1?app={q['app']}&ep={ep}&fp={pin or q['pin']}&ch={q['challenge']}&exp={q['expires']}"


def wrong_pin(pin: str) -> str:
    """A different, well-formed pin (the first hex digit rotated)."""
    return format((int(pin[0], 16) + 1) % 16, "x") + pin[1:]


# ---------------------------------------------------------------------------------------------------------------------
# Bridging (test-environment substitute for mDNS between emulators and the host)


@dataclasses.dataclass
class SideNet:
    role: str
    listen_port: int  # fixed listener port on the device (Debug hook MOCHILA_SYNC_PORT / mochila.sync.port)
    forward_port: int | None = None  # host port `adb forward`ed to listen_port (Android sides)
    serial: str | None = None

    @property
    def platform(self) -> str:
        return platform_of(self.role)


def assign_network(roles: tuple[str, ...], base_port: int, serials: dict[str, str] | None = None) -> dict[str, SideNet]:
    """Distinct fixed listener ports per side (the Mac and the iOS simulators share one network stack) and a host
    forward port for every Android side."""
    out = {}
    for i, role in enumerate(roles):
        net = SideNet(role, base_port + i)
        if net.platform == "android":
            net.forward_port = base_port + 10 + i
            net.serial = (serials or {}).get(role)
        out[role] = net
    return out


def endpoint_for(dialer: SideNet, target: SideNet) -> tuple[str, int] | None:
    """How `dialer` reaches `target`'s listener, or None when real Bonjour works (Mac and iOS simulators)."""
    if target.platform == "android":
        # Through the host forward: the Mac and simulators dial loopback, another emulator dials its host alias.
        return ("10.0.2.2" if dialer.platform == "android" else "127.0.0.1", target.forward_port)
    if dialer.platform == "android":
        return ("10.0.2.2", target.listen_port)
    return None


def advertised_endpoint(side: SideNet, other: SideNet) -> tuple[str, int] | None:
    """What `side` advertises as its own endpoint (MOCHILA_SYNC_ENDPOINT / mochila.sync.endpoint: the QR's `ep` and the
    endpoints sent in PAIR_HELLO), i.e. how `other` reaches `side`. Never `side`'s way to the other device: an emulator
    advertising its peer's forward made the peer store, and later dial, its own address."""
    return endpoint_for(other, side)


def needs_fixed_ports(roles: tuple[str, str]) -> bool:
    return any(platform_of(r) == "android" for r in roles)


# ---------------------------------------------------------------------------------------------------------------------
# Redaction of what leaves the devices (mirrors SyncDiagnostics.redact, plus QR payloads and pairing codes)

_REDACTIONS = [
    (re.compile(r"mochila-sync:1\?[^\s\"']*"), "<qr>"),
    (re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"), "<uuid>"),
    (re.compile(r"[0-9A-Fa-f]{12,}"), "<hex>"),
    (re.compile(r"\b\d{1,3}(\.\d{1,3}){3}\b"), "<ip>"),
]


# Device names that may identify the owner (macOS shows the computer name, «MacBook Pro de …», in «Al día con …»
# and the capacity lines). Registered once per run from this Mac; replaced by <device> in steps.log and summaries.
_NAMES: set[str] = set()


def register_names(*names: str) -> None:
    for n in names:
        n = (n or "").strip()
        if len(n) >= 3:
            _NAMES.add(n)


def host_names() -> list[str]:
    """This Mac's computer name, local host name and host name: the names the Debug apps and Bonjour show."""
    out = []
    for key in ("ComputerName", "LocalHostName", "HostName"):
        try:
            r = subprocess.run(["scutil", "--get", key], capture_output=True, text=True, timeout=5)
            if r.returncode == 0:
                out.append(r.stdout.strip())
        except (OSError, subprocess.SubprocessError):
            pass
    import socket
    h = socket.gethostname()
    out += [h, h.removesuffix(".local")]
    return out


# The name the e2e Mac app gives its peers (Debug hook MOCHILA_SYNC_DEVICE_NAME): artifacts are kept next to the docs
# of a public repository, so the iPad and Android screenshots must not show this Mac's computer name.
E2E_MAC_NAME = "Mac de prueba"


def redact_names(text: str) -> str:
    for name in sorted(_NAMES, key=len, reverse=True):
        text = text.replace(name, "<device>")
    return text


def redact(text: str, extra: list[str] = ()) -> str:
    for pattern, repl in _REDACTIONS:
        text = pattern.sub(repl, text)
    for secret in extra:
        if secret:
            text = text.replace(secret, "<redacted>")
    return redact_names(text)


# ---------------------------------------------------------------------------------------------------------------------
# Logical library summaries (verification on copied-out databases)


def _columns(db: sqlite3.Connection, table: str) -> set[str]:
    return {r[1] for r in db.execute(f"PRAGMA table_info({table})")}


def _digest(*parts) -> str:
    h = hashlib.sha256()
    for p in parts:
        h.update(p if isinstance(p, bytes) else str("" if p is None else p).encode())
        h.update(b"\0")
    return h.hexdigest()[:16]


def libreta_summary(db_path: Path, title: str) -> dict | None:
    """A notebook as content: live pages in order, per page the sorted digests of its elements (kind, data, stroke
    bytes), and its placement (the title of its folder, None at the root). Local IDs and timestamps differ between
    libraries and are left out."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = db.execute("SELECT id, folder_id FROM notebooks WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
        if not row:
            return None
        pages = [r[0] for r in db.execute(
            "SELECT id FROM pages WHERE notebook_id = ? AND deleted_at IS NULL ORDER BY sort_key", (row[0],))]
        elements = []
        for page in pages:
            rows = db.execute("SELECT kind, data_json, stroke_blob FROM elements WHERE page_id = ?", (page,)).fetchall()
            elements.append(sorted(_digest(k, _strip_ids(d), b or b"") for k, d, b in rows))
        return {"title": title, "pages": len(pages), "elements": elements, "folder": _folder_title(db, row[1])}
    finally:
        db.close()


def _folder_title(db: sqlite3.Connection, folder_id: str | None) -> str | None:
    if not folder_id:
        return None
    f = db.execute("SELECT title FROM folders WHERE id = ? AND deleted_at IS NULL", (folder_id,)).fetchone()
    return f[0] if f else "<missing>"


def libreta_placement(db_path: Path, titles: list[str]) -> dict[str, str | None]:
    """RFC «Adapter obligations» / WIRE «Placement»: for each live folder or notebook named in `titles`, the title of
    its parent folder (None at the library root, «<missing>» when the parent is not live, «<absent>» when the item is
    not live)."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        out: dict[str, str | None] = {}
        for t in titles:
            row = (db.execute("SELECT folder_id FROM notebooks WHERE title = ? AND deleted_at IS NULL", (t,)).fetchone()
                   or db.execute("SELECT parent_id FROM folders WHERE title = ? AND deleted_at IS NULL", (t,)).fetchone())
            out[t] = _folder_title(db, row[0]) if row else "<absent>"
        return out
    finally:
        db.close()


def trashed_notebook(db_path: Path, title: str) -> bool:
    """Whether the notebook `title` sits in Libreta's «Papelera» (a row with `deleted_at` set) and has no live copy."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        live = db.execute("SELECT 1 FROM notebooks WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
        gone = db.execute("SELECT 1 FROM notebooks WHERE title = ? AND deleted_at IS NOT NULL", (title,)).fetchone()
        return live is None and gone is not None
    finally:
        db.close()


_ID_KEYS = re.compile(r'"(id|[a-zA-Z]+Id)"\s*:\s*"[^"]*"')


def _strip_ids(text: str | None) -> str:
    return _ID_KEYS.sub('"\\1":"*"', text or "")


def lienzo_summary(db_path: Path, title: str) -> dict | None:
    """A board as content: its cards (kind, content without local IDs, color), arrow labels and child board titles.
    Positions are derived per device for column cards and are left out (WIRE.md «Lienzo records»)."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = db.execute("SELECT id, parent_id FROM boards WHERE title = ? AND deleted = 0", (title,)).fetchone()
        if not row:
            return None
        live = " AND deleted = 0" if "deleted" in _columns(db, "items") else ""
        items = sorted(_digest(k, _strip_ids(c), col) for k, c, col in db.execute(
            f"SELECT kind, content, color FROM items WHERE board_id = ?{live}", (row[0],)))
        labels = sorted((r[0] or "") for r in db.execute(
            "SELECT label FROM connections WHERE board_id = ? AND deleted = 0", (row[0],)))
        children = sorted(r[0] for r in db.execute(
            "SELECT title FROM boards WHERE parent_id = ? AND deleted = 0", (row[0],)))
        parent = None
        if row[1]:
            p = db.execute("SELECT title FROM boards WHERE id = ? AND deleted = 0", (row[1],)).fetchone()
            parent = p[0] if p else "<missing>"
        texts = sorted(_note_text(c) for (c,) in db.execute(
            f"SELECT content FROM items WHERE board_id = ?{live}", (row[0],)))
        return {"title": title, "items": items, "texts": texts, "connections": labels, "children": children,
                "parent": parent}
    finally:
        db.close()


def has_scope_exit(db_path: Path, title: str) -> bool:
    """True when the board's sync head on this device is a scope exit (`exit`): the controller shows the detached
    notice (`sync.detached.<doc>`) from that head. The fake world records the notice itself in `notices`."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        if "notices" in tables:
            return db.execute("SELECT 1 FROM notices WHERE doc = ?", (title,)).fetchone() is not None
        if not {"lienzo_sync_ids", "mochila_sync_heads", "mochila_sync_revisions"} <= tables:
            return False
        row = db.execute("""
            SELECT 1 FROM boards b JOIN lienzo_sync_ids i ON i.kind = 'board' AND i.local = b.id
            JOIN mochila_sync_heads h ON h.doc = i.logical JOIN mochila_sync_revisions r ON r.doc = h.doc AND r.rev = h.rev
            WHERE b.title = ? AND b.deleted = 0 AND r.kind = 'exit'""", (title,)).fetchone()
        return row is not None
    finally:
        db.close()


def _note_text(content: str) -> str:
    try:
        v = json.loads(content or "{}")
    except ValueError:
        return ""
    return str(v.get("text") or v.get("title") or "")


def library_titles(db_path: Path, app: str) -> list[str]:
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        if app == "libreta":
            q = "SELECT title FROM notebooks WHERE deleted_at IS NULL UNION ALL SELECT title FROM folders WHERE deleted_at IS NULL"
        else:
            q = "SELECT title FROM boards WHERE deleted = 0"
        return sorted(r[0] for r in db.execute(q))
    finally:
        db.close()


def summarize(app: str, db_path: Path, title: str) -> dict | None:
    return (libreta_summary if app == "libreta" else lienzo_summary)(db_path, title)


def db_contains_text(db_path: Path, needle: str) -> bool:
    """Whether any text column of any table holds `needle` (a title that must not have travelled)."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        for (table,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"):
            for col in [r[1] for r in db.execute(f'PRAGMA table_info("{table}")') if (r[2] or "").upper() in ("TEXT", "")]:
                try:
                    if db.execute(f'SELECT 1 FROM "{table}" WHERE instr("{col}", ?) > 0 LIMIT 1', (needle,)).fetchone():
                        return True
                except sqlite3.DatabaseError:
                    continue
        return False
    finally:
        db.close()


def snapshot_db(src: Path, dest: Path) -> Path:
    """A consistent single-file copy of a (possibly open, WAL) SQLite database."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    s = sqlite3.connect(f"file:{src}?mode=ro", uri=True)
    d = sqlite3.connect(dest)
    try:
        s.backup(d)
    finally:
        d.close()
        s.close()
    return dest


DOC_BYTES_RE = re.compile(r"\bsync (?:session|round)\b[^\n]*?\bbytesIn=(\d+)[^\n]*?\bbytesOut=(\d+)")


def document_bytes(diagnostics: str) -> int | None:
    """Document bytes of the last finished session in the redacted diagnostics (`sync session … bytesIn=n bytesOut=n`),
    or None when the controller logged no counter."""
    found = DOC_BYTES_RE.findall(diagnostics)
    if not found:
        return None
    i, o = found[-1]
    return int(i) + int(o)


# ---------------------------------------------------------------------------------------------------------------------
# Report


@dataclasses.dataclass
class Check:
    name: str
    status: str  # pass | fail | blocked | skipped
    detail: str = ""
    device: str | None = None
    step: str | None = None


class Report:
    STATUSES = ("pass", "fail", "blocked", "skipped")

    def __init__(self, root: Path, app: str):
        self.root = root
        self.app = app
        self.checks: list[Check] = []
        self.lock = threading.Lock()

    def add(self, check: Check):
        with self.lock:
            self.checks.append(check)
        print(f"{check.status.upper():7} {check.name}" + (f" — {check.detail}" if check.detail else ""), flush=True)

    def counts(self) -> dict[str, int]:
        return {s: sum(1 for c in self.checks if c.status == s) for s in self.STATUSES}

    @property
    def ok(self) -> bool:
        return self.counts()["fail"] == 0

    def write(self, complete: bool = True):
        """summary.json and summary.txt. Rewritten after every pair with `complete: false`, so a run that dies (even
        SIGKILL) leaves the checks recorded so far; the final write says whether the run completed."""
        self.root.mkdir(parents=True, exist_ok=True)
        with self.lock:
            checks = list(self.checks)
        data = {"app": self.app, "complete": complete, "counts": self.counts(),
                "checks": [{k: redact_names(v) if isinstance(v, str) else v for k, v in dataclasses.asdict(c).items()}
                           for c in checks]}
        _atomic_write(self.root / "summary.json", json.dumps(data, indent=2, ensure_ascii=False) + "\n")
        lines = [f"sync e2e · {self.app} · " + " ".join(f"{k}={v}" for k, v in self.counts().items())
                 + ("" if complete else " · PARTIAL (the run is in progress or was aborted)")]
        for status in self.STATUSES:
            group = [c for c in self.checks if c.status == status]
            if not group:
                continue
            lines.append(f"\n{status.upper()} ({len(group)})")
            for c in group:
                where = f" [step {c.step} on {c.device}]" if c.step or c.device else ""
                lines.append(redact_names(f"  {c.name}{where}" + (f": {c.detail}" if c.detail else "")))
        _atomic_write(self.root / "summary.txt", "\n".join(lines) + "\n")
        return "\n".join(lines)


# ---------------------------------------------------------------------------------------------------------------------
# Sides: one device running the step test, driven through the step protocol


class Side:
    """One device of a pair. `send` runs a step on it and returns the step's `out` (raises HarnessError on failure)."""

    platform = "?"

    def __init__(self, role: str, app: AppSpec, net: SideNet, artifacts: Path, label: str):
        self.role = role
        self.app = app
        self.net = net
        self.artifacts = artifacts
        self.label = label  # e.g. "A=mac"
        self.seq = 0
        (artifacts / "steps").mkdir(parents=True, exist_ok=True)
        self.timeline = (artifacts / "steps.log").open("a")

    # -- protocol
    def send(self, step: str, args: dict | None = None, timeout: float = 120) -> dict:
        self.seq += 1
        seq = self.seq
        started = time.monotonic()
        cmd = {"seq": seq, "step": step, "args": args or {}, "timeout": timeout}
        self._log(f"-> {seq} {step} {redact(json.dumps(args or {}, ensure_ascii=False))}")
        try:
            result = self._exchange(cmd, timeout + 30)
        except HarnessError as e:
            e.device = e.device or self.label
            e.step = e.step or step
            self._log(f"<- {seq} {step} ERROR {e}")
            raise
        shot = result.get("screenshot")
        if shot:
            self._fetch_screenshot(shot, self.artifacts / "steps" / f"{seq:02d}-{self.role}-{step}.png")
        for extra in result.get("screenshots") or []:  # taken mid-step, before the step acted: <seq>-<step>-<label>.png
            label = Path(extra).stem.removeprefix(f"{seq}-{step}-")
            self._fetch_screenshot(extra, self.artifacts / "steps" / f"{seq:02d}-{self.role}-{step}-{label}.png")
        took = time.monotonic() - started
        self._log(f"<- {seq} {step} {'ok' if result.get('ok') else 'FAILED'} {took:.1f}s "
                  f"{redact(json.dumps(result.get('out') or {}, ensure_ascii=False))} {redact(result.get('error') or '')}")
        if not result.get("ok"):
            raise HarnessError(result.get("error") or "step failed", self.label, step)
        return result.get("out") or {}

    def _log(self, line: str):
        line = redact_names(line)
        self.timeline.write(f"{_dt.datetime.now().strftime('%H:%M:%S.%f')[:-3]} {self.label} {line}\n")
        self.timeline.flush()

    # -- to implement
    def start(self, config: dict):
        raise NotImplementedError

    def stop(self):
        pass

    def kill(self):
        """Interrupted run: end the driver's whole process group (xcodebuild, log stream, am instrument) at once."""
        proc = getattr(self, "proc", None)
        if not proc or proc.poll() is not None:
            return
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(proc.pid, sig)
            except (ProcessLookupError, PermissionError):
                return
            try:
                proc.wait(5)
                return
            except subprocess.TimeoutExpired:
                continue

    def _exchange(self, cmd: dict, timeout: float) -> dict:
        raise NotImplementedError

    def _fetch_screenshot(self, name: str, dest: Path):
        pass

    def copy_db(self, dest: Path) -> Path:
        raise NotImplementedError

    def diagnostics(self) -> str:
        return ""

    @property
    def edits_on_host(self) -> bool:
        """Apple libraries are on this Mac's file system: seeds and edits go through the app's CLI (the running app
        sees them as it sees agent edits). Android edits run inside the app process (step `seed`/`edit`)."""
        return False

    def cli(self, *args: str) -> str:
        raise HarnessError("no CLI on this side", self.label)


class ExchangeSide(Side):
    """macOS app or iPad simulator: the step test reads commands from and writes answers to a /private/tmp directory
    (the simulator shares this Mac's file system)."""

    def __init__(self, role, app, net, artifacts, label, driver: list[str], run_id: str):
        super().__init__(role, app, net, artifacts, label)
        self.platform = platform_of(role)
        self.driver = driver
        self.dir = Path(tempfile.mkdtemp(prefix=f"mochila-e2e-{run_id}-{role}-", dir=EXCHANGE_ROOT))
        self.home = self.dir / "library"
        self.home.mkdir()
        (self.dir / "shots").mkdir()
        self.proc: subprocess.Popen | None = None

    @property
    def edits_on_host(self) -> bool:
        return True

    def start(self, config: dict):
        config = dict(config, home=str(self.home), dir=str(self.dir),
                      diagnostics=str(self.dir / "diagnostics.log"))
        _atomic_write(self.dir / "config.json", json.dumps(config, indent=2))
        log = (self.artifacts / "devices" / self.role)
        log.mkdir(parents=True, exist_ok=True)
        cmd = self.driver + ["session", self.app.name, str(self.dir), str(log)]
        with (log / "driver.log").open("w") as out:
            self.proc = subprocess.Popen(cmd, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
        self._wait_file(self.dir / "ready.json", 900, "the step test did not start (see devices/*/driver.log)")

    def _wait_file(self, path: Path, timeout: float, what: str) -> dict:
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if path.exists():
                try:
                    return json.loads(path.read_text())
                except ValueError:
                    pass  # being written
            if self.proc and self.proc.poll() is not None:
                raise HarnessError(f"{what}: the driver exited with {self.proc.returncode}", self.label)
            time.sleep(0.2)
        raise HarnessError(f"{what}: timed out after {int(timeout)} s", self.label)

    def _exchange(self, cmd, timeout):
        _atomic_write(self.dir / f"cmd-{cmd['seq']}.json", json.dumps(cmd))
        return self._wait_file(self.dir / f"done-{cmd['seq']}.json", timeout, f"no answer to step {cmd['step']}")

    def _fetch_screenshot(self, name, dest):
        src = self.dir / "shots" / name
        if src.exists():
            shutil.copyfile(src, dest)

    def stop(self):
        if self.proc and self.proc.poll() is None:
            try:
                self._exchange({"seq": self.seq + 1, "step": "quit", "args": {}}, 30)
            except HarnessError:
                pass
            try:
                self.proc.wait(60)
            except subprocess.TimeoutExpired:
                os.killpg(self.proc.pid, 15)
        subprocess.run(self.driver + ["stop", self.app.name, str(self.dir), str(self.artifacts / "devices" / self.role)],
                       capture_output=True)
        diag = self.dir / "diagnostics.log"
        if diag.exists():
            (self.artifacts / "diagnostics").mkdir(exist_ok=True)
            (self.artifacts / "diagnostics" / f"{self.role}.log").write_text(redact(diag.read_text(errors="replace")))

    def kill(self):
        super().kill()
        subprocess.run(self.driver + ["stop", self.app.name, str(self.dir), str(self.artifacts / "devices" / self.role)],
                       capture_output=True, timeout=60)

    def copy_db(self, dest):
        return snapshot_db(self.home / self.app.db_name, dest)

    def diagnostics(self):
        p = self.dir / "diagnostics.log"
        return redact(p.read_text(errors="replace")) if p.exists() else ""

    def cli(self, *args):
        if not self.app.cli.exists():
            raise HarnessError(f"the {self.app.name} CLI is not built ({self.app.cli})", self.label)
        # Lienzo records the actor: host edits are the user's unless an operation says --actor (the agent batch).
        env = dict(os.environ, **{self.app.home_env: str(self.home), "LIENZO_ACTOR": "user"})
        r = subprocess.run([str(self.app.cli), *args, "--home", str(self.home)], capture_output=True, text=True, env=env)
        self._log(f"cli {self.app.name} {' '.join(args)} -> {r.returncode}")
        if r.returncode != 0:
            raise HarnessError(f"{self.app.name} {args[0]} failed: {r.stderr.strip()[:300]}", self.label)
        return r.stdout

    def remove(self):
        shutil.rmtree(self.dir, ignore_errors=True)


class AdbSide(Side):
    """An Android emulator: commands go into the app's files/mochila-e2e through `run-as` (debuggable build)."""

    platform = "android"
    DIR = "files/mochila-e2e"

    def __init__(self, role, app, net, artifacts, label, adb: str, driver: list[str]):
        if net.serial in FORBIDDEN_SERIALS or not net.serial:
            raise HarnessError(f"refusing to drive {net.serial!r}", label)
        super().__init__(role, app, net, artifacts, label)
        self.adb = adb
        self.driver = driver
        self.proc: subprocess.Popen | None = None

    def _call(self, argv: list[str], input: bytes | None = None) -> subprocess.CompletedProcess:
        """Every adb call is bounded: an emulator that stops answering (full disk, wedged adbd) fails the direction
        instead of hanging the run while it holds the GUI and emulator locks."""
        try:
            return subprocess.run([self.adb, "-s", self.net.serial, *argv], input=input, capture_output=True,
                                  timeout=ADB_TIMEOUT)
        except subprocess.TimeoutExpired:
            raise HarnessError(f"adb {' '.join(argv[:3])} did not answer within {ADB_TIMEOUT:g} s "
                               f"({self.net.serial} is not responding)", self.label) from None

    def _adb(self, *args, input: bytes | None = None, check=True) -> bytes:
        try:
            r = self._call(list(args), input=input)
        except HarnessError:
            if check:
                raise
            return b""  # best-effort cleanup (forward --remove, force-stop): teardown goes on
        if check and r.returncode != 0:
            raise HarnessError(f"adb {' '.join(args[:3])} failed: {r.stderr.decode(errors='replace')[:200]}", self.label)
        return r.stdout

    def _run_as(self, script: str, check=True) -> bytes:
        return self._adb("shell", f"run-as {self.app.android_package} sh -c '{script}'", check=check)

    def _put(self, name: str, data: bytes):
        b64 = base64.b64encode(data).decode()
        self._run_as(f"mkdir -p {self.DIR} && echo {b64} | base64 -d > {self.DIR}/{name}.tmp && mv {self.DIR}/{name}.tmp {self.DIR}/{name}")

    def _get(self, path: str) -> bytes | None:
        r = self._call(["exec-out", "run-as", self.app.android_package, "cat", path])
        return r.stdout if r.returncode == 0 and not r.stdout.startswith(b"cat:") else None

    def start(self, config):
        self._run_as(f"rm -rf {self.DIR}", check=False)
        self.config = dict(config, diagnostics=f"{self.DIR}/diagnostics.log")
        self._put("config.json", json.dumps(self.config).encode())
        self._adb("forward", f"tcp:{self.net.forward_port}", f"tcp:{self.net.listen_port}")
        self._spawn()
        self._wait(f"{self.DIR}/ready.json", 300, "the instrumentation did not start (see devices/*/driver.log)")

    def _spawn(self):
        log = self.artifacts / "devices" / self.role
        log.mkdir(parents=True, exist_ok=True)
        cmd = self.driver + ["session", self.app.name, self.net.serial, str(log)]
        with (log / "driver.log").open("a") as out:
            self.proc = subprocess.Popen(cmd, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)

    def _relaunch(self, seq: int, timeout: float) -> dict:
        """A real app restart, which the instrumentation cannot do from inside the app's process: «quit» ends the
        session (the activity closes), `am force-stop` ends the process, and a new instrumentation session starts the
        app again on the same library (only the exchange files of the old session are removed). The new session reads
        its first command from `firstSeq`, so the step numbering goes on."""
        self._put(f"cmd-{seq}.json", json.dumps({"seq": seq, "step": "quit", "args": {}, "timeout": 30}).encode())
        self._wait(f"{self.DIR}/done-{seq}.json", 60, "no answer to «quit» before the restart")
        if self.proc:
            try:
                self.proc.wait(60)
            except subprocess.TimeoutExpired:
                os.killpg(self.proc.pid, 15)
        self._adb("shell", "am", "force-stop", self.app.android_package)
        self._run_as(f"rm -f {self.DIR}/ready.json {self.DIR}/cmd-*.json {self.DIR}/done-*.json")
        self.config = dict(self.config or {}, firstSeq=seq + 1)
        self._put("config.json", json.dumps(self.config).encode())
        self._spawn()
        ready = self._wait(f"{self.DIR}/ready.json", min(timeout, 300), "the app did not come back after the restart")
        if not ready.get("ok", True):
            raise HarnessError(f"the app did not come back after the restart: {ready.get('error')}", self.label, "relaunch")
        return {"seq": seq, "step": "relaunch", "ok": True, "out": {"restarted": True}}

    def _wait(self, path, timeout, what) -> dict:
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            data = self._get(path)
            if data:
                try:
                    return json.loads(data)
                except ValueError:
                    pass
            if self.proc and self.proc.poll() is not None:
                raise HarnessError(f"{what}: the instrumentation exited with {self.proc.returncode}", self.label)
            time.sleep(0.5)
        raise HarnessError(f"{what}: timed out after {int(timeout)} s", self.label)

    def _exchange(self, cmd, timeout):
        if cmd["step"] == "relaunch":
            return self._relaunch(cmd["seq"], timeout)
        self._put(f"cmd-{cmd['seq']}.json", json.dumps(cmd).encode())
        return self._wait(f"{self.DIR}/done-{cmd['seq']}.json", timeout, f"no answer to step {cmd['step']}")

    def _fetch_screenshot(self, name, dest):
        data = self._get(f"{self.DIR}/shots/{name}")
        if data:
            dest.write_bytes(data)

    def stop(self):
        if self.proc and self.proc.poll() is None:
            try:
                self._exchange({"seq": self.seq + 1, "step": "quit", "args": {}}, 30)
            except HarnessError:
                pass
            try:
                self.proc.wait(60)
            except subprocess.TimeoutExpired:
                os.killpg(self.proc.pid, 15)
        self._adb("forward", "--remove", f"tcp:{self.net.forward_port}", check=False)
        diag = self.diagnostics()
        if diag:
            (self.artifacts / "diagnostics").mkdir(exist_ok=True)
            (self.artifacts / "diagnostics" / f"{self.role}.log").write_text(diag)

    def kill(self):
        super().kill()
        self._adb("shell", "am", "force-stop", self.app.android_package, check=False)
        self._adb("forward", "--remove", f"tcp:{self.net.forward_port}", check=False)

    def copy_db(self, dest):
        tmp = Path(tempfile.mkdtemp(prefix="mochila-e2e-db-"))
        try:
            base = f"{self.DIR}/library/{self.app.db_name}"
            data = self._get(base)
            if data is None:
                raise HarnessError("the library database is not on the device", self.label)
            (tmp / self.app.db_name).write_bytes(data)
            for suffix in ("-wal", "-shm"):
                extra = self._get(base + suffix)
                if extra is not None:
                    (tmp / (self.app.db_name + suffix)).write_bytes(extra)
            return snapshot_db(tmp / self.app.db_name, dest)
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    def diagnostics(self):
        data = self._get(f"{self.DIR}/diagnostics.log")
        return redact(data.decode(errors="replace")) if data else ""


def _atomic_write(path: Path, text: str):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text)
    os.replace(tmp, path)


# ---------------------------------------------------------------------------------------------------------------------
# Locks (shared GUI lock, emulator lock compatible with libreta/android/app/scripts/emulator-lock.sh)


def _started(pid: int) -> str:
    r = subprocess.run(["ps", "-p", str(pid), "-o", "lstart="], capture_output=True, text=True)
    return r.stdout.strip()


class DirLock:
    """`mkdir` lock. With `owner=True` it writes `<pid> <start time>` and takes over a lock whose holder is gone (an
    ownerless lock counts as gone after 30 s). With `write_owner=True` only (the shared GUI lock, which other suites take
    with a bare `mkdir`) it writes its owner too and takes over only a lock whose recorded owner is gone, so an
    interrupted run cannot leave the GUI lock behind for the next one, and other suites' locks are never touched."""

    def __init__(self, path: Path, owner: bool, wait: float, poll: float = 5, write_owner: bool = False):
        self.path, self.owner, self.wait, self.poll = path, owner, wait, poll
        self.write_owner = owner or write_owner
        self.me = f"{os.getpid()} {_started(os.getpid())}"
        self.held = False

    def _stale(self) -> bool:
        try:
            owner = (self.path / "owner").read_text().strip()
        except OSError:
            return self.owner and self.path.exists() and time.time() - self.path.stat().st_mtime > 30
        pid, _, since = owner.partition(" ")
        if not pid.isdigit():
            return True
        try:
            os.kill(int(pid), 0)
        except ProcessLookupError:
            return True
        except PermissionError:
            pass
        return _started(int(pid)) != since

    def acquire(self) -> bool:
        end = time.monotonic() + self.wait
        while True:
            try:
                self.path.mkdir()
                if self.write_owner:
                    (self.path / "owner").write_text(self.me + "\n")
                self.held = True
                return True
            except FileExistsError:
                if self.write_owner and self._stale():
                    print(f"Taking over a stale lock {self.path}", flush=True)
                    shutil.rmtree(self.path, ignore_errors=True)
                    continue
            if time.monotonic() >= end:
                return False
            time.sleep(self.poll)

    def release(self):
        if self.held:
            shutil.rmtree(self.path, ignore_errors=True)
            self.held = False


# ---------------------------------------------------------------------------------------------------------------------
# Scenarios


@dataclasses.dataclass
class Ctx:
    app: AppSpec
    pair: str
    direction: str
    a: Side
    b: Side
    nets: dict[str, SideNet]
    report: Report
    artifacts: Path
    inject: str | None = None
    timeout: float = 180
    pairing: str = "qr"
    free_mb: str | None = None
    pause_wait: float = 15
    big_pdf_mb: int = 0
    checkpoint_n: int = 0
    peer_of: dict = dataclasses.field(default_factory=dict)
    soft_failures: list = dataclasses.field(default_factory=list)
    # The side that proposes the first selection after pairing (the other waits for it).
    proposer: Side | None = None

    @property
    def name(self) -> str:
        return f"{self.pair}/{self.direction}"

    def check(self, name: str, ok: bool, detail: str = "", device: str | None = None, step: str | None = None,
              soft: bool = False):
        """Records the check; a failed check stops the scenario unless `soft` (later checks can still run)."""
        self.report.add(Check(f"{self.name} {name}", "pass", "", device, step) if ok else
                        Check(f"{self.name} {name}", "fail", detail, device, step))
        if not ok:
            error = HarnessError(f"{name}: {detail}", device, step)
            if not soft:
                raise error
            self.soft_failures.append(error)

    def note(self, name: str, status: str, detail: str):
        self.report.add(Check(f"{self.name} {name}", status, detail))


def both(fa: Callable[[], dict], fb: Callable[[], dict]) -> tuple[dict, dict]:
    """Runs two device steps at once (the sides block on each other, e.g. pairing)."""
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        x, y = pool.submit(fa), pool.submit(fb)
        return x.result(), y.result()


def seed(ctx: Ctx, side: Side, spec: dict):
    """Creates the side's starting content (`spec` as in SEEDS), on the host CLI or in the app process."""
    if not side.edits_on_host:
        side.send("seed", spec)
        return
    for op in spec["ops"]:
        side.cli(*op)


def edit(ctx: Ctx, side: Side, ops: list[list[str]], label: str):
    if side.edits_on_host:
        for op in ops:
            side.cli(*op)
    else:
        side.send("edit", {"ops": ops, "label": label})


def checkpoint(ctx: Ctx, label: str) -> dict[str, Path]:
    ctx.checkpoint_n += 1
    out = {}
    for side in (ctx.a, ctx.b):
        dest = ctx.artifacts / "db" / f"{ctx.checkpoint_n:02d}-{label}" / f"{side.role}.sqlite"
        out[side.role] = side.copy_db(dest)
    return out


def write_summaries(ctx: Ctx, dbs: dict[str, Path], titles: list[str]):
    for role, db in dbs.items():
        data = {"titles": library_titles(db, ctx.app.name), "documents": {t: summarize(ctx.app.name, db, t) for t in titles}}
        (db.parent / f"{role}.summary.json").write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")


def cli_checks(ctx: Ctx, dbs: dict[str, Path], title: str):
    """`<app> sync status --json` and `<app> export` on the copied databases, when the CLI supports them."""
    cli = ctx.app.cli
    if isinstance(ctx.a, FakeSide):
        ctx.note("cli-export", "skipped", "fake driver (no real libraries)")
        return
    if not cli.exists():
        ctx.note("cli-export", "skipped", f"{cli} is not built")
        return
    probe = subprocess.run([str(cli), "sync", "status", "--help"], capture_output=True)
    for role, db in dbs.items():
        home = db.parent / f"{role}-home"
        home.mkdir(exist_ok=True)
        shutil.copyfile(db, home / ctx.app.db_name)
        if probe.returncode == 0:
            r = subprocess.run([str(cli), "sync", "status", "--json", "--home", str(home)], capture_output=True, text=True)
            (db.parent / f"{role}.sync-status.json").write_text(redact(r.stdout))
        fmt = ["--format", "libreta"] if ctx.app.name == "libreta" else ["--format", "lienzo"]
        out = db.parent / f"{role}.{ctx.app.name}"
        r = subprocess.run([str(cli), "export", title, *fmt, "-o", str(out), "--home", str(home)], capture_output=True, text=True)
        if r.returncode != 0:
            ctx.note(f"cli-export {role}", "fail", r.stderr.strip()[:200])
    if probe.returncode != 0:
        ctx.note("cli-sync-status", "skipped", f"this {ctx.app.name} CLI has no 'sync status' yet")


def verify_same(ctx: Ctx, label: str, titles: list[str]) -> dict[str, Path]:
    dbs = checkpoint(ctx, label)
    write_summaries(ctx, dbs, titles)
    for t in titles:
        sa = summarize(ctx.app.name, dbs[ctx.a.role], t)
        sb = summarize(ctx.app.name, dbs[ctx.b.role], t)
        # Soft: a difference is recorded and the scenario goes on, so the later checks (edits, pending batch, move,
        # revoke) still report.
        ctx.check(f"{label}: «{t}» identical on both sides", sa is not None and sa == sb,
                  f"A={_short(sa)} B={_short(sb)}", ctx.b.label, label, soft=True)
    return dbs


def _short(s) -> str:
    return "missing" if s is None else hashlib.sha256(json.dumps(s, sort_keys=True).encode()).hexdigest()[:10] + \
        (f"({s.get('pages')}p)" if "pages" in s else f"({len(s.get('items', []))} cards)")


def sync_round(ctx: Ctx, initiator: Side, label: str) -> int | None:
    """«Sincronizar ahora» on `initiator`, then both sides «Al día». Returns the document bytes of the round as the
    initiator's diagnostics report them (None without a counter)."""
    peer = ctx.peer_of[initiator.role]
    initiator.send("syncNow", {"peer": peer})
    both(lambda: ctx.a.send("waitUpToDate", {"peer": ctx.peer_of[ctx.a.role]}, ctx.timeout),
         lambda: ctx.b.send("waitUpToDate", {"peer": ctx.peer_of[ctx.b.role]}, ctx.timeout))
    return document_bytes(initiator.diagnostics())


def pair(ctx: Ctx, known: dict[str, set[str]] | None = None):
    """Pairs ctx.a (shows the QR, proposes) with ctx.b. `known`: pins a side was already paired with before (the
    middle device of a chain); the check is then that each side gained exactly one new device."""
    known = known or {}
    a, b = ctx.a, ctx.b
    both(lambda: a.send("enable"), lambda: b.send("enable"))
    # QR by default; `--pairing code` compares codes (on in the apps since 2026-12-17) where discovery reaches both.
    code_pairing = (ctx.pairing == "code" and endpoint_for(ctx.nets[b.role], ctx.nets[a.role]) is None
                    and ctx.inject != "wrong-pin")
    if code_pairing:
        # Real Bonjour between the Mac and simulators: both codes read through accessibility.
        ca, cb = both(lambda: a.send("startCode", {}, ctx.timeout), lambda: b.send("startCode", {"peerHint": a.platform}, ctx.timeout))
        ctx.check("pairing codes match", bool(ca.get("code")) and ca.get("code") == cb.get("code"),
                  "codes differ or are missing", b.label, "startCode")
    else:
        payload = a.send("showQR")["payload"]
        q = parse_qr(payload)
        ctx.check("QR payload is for this app", q["app"] == ctx.app.name, q["app"], a.label, "showQR")
        endpoint = endpoint_for(ctx.nets[b.role], ctx.nets[a.role])
        rewritten = rewrite_qr(payload, endpoint, wrong_pin(q["pin"]) if ctx.inject == "wrong-pin" else None)
        b.send("injectQR", {"payload": rewritten})
    ra, rb = both(lambda: a.send("confirm", {"accept": True}, ctx.timeout), lambda: b.send("confirm", {"accept": True}, ctx.timeout))
    pa, pb = a.send("peers"), b.send("peers")
    new_a = [p for p in pa.get("pins", []) if p not in known.get(a.role, set())]
    new_b = [p for p in pb.get("pins", []) if p not in known.get(b.role, set())]
    ctx.check("paired: each side lists exactly one " + ("new device" if known else "device"),
              len(new_a) == 1 and len(new_b) == 1, f"A lists {len(new_a)} new, B lists {len(new_b)} new", b.label, "peers")
    ctx.peer_of = {a.role: new_a[0], b.role: new_b[0]}
    # Each side lists the other's pin: the same pin on both means the two devices share one sync identity (e.g. two
    # emulator clones that kept one AndroidKeyStore key); nothing can sync then, so stop here with that reason.
    ctx.check("paired: the two sides have different sync identities", ctx.peer_of[a.role] != ctx.peer_of[b.role],
              "both sides present the same pin (a cloned identity: reinstall the app, do not `install -r`)", b.label, "peers")
    # One proposer per new pair (WIRE.md «Session engine» 3): the side that showed the QR, or the code screen the lower
    # pin dialed, chooses; the other shows «Esperando a que … elija qué sincronizar». Never both, never neither.
    wa, wb = both(lambda: a.send("awaiting", {"peer": ctx.peer_of[a.role]}),
                  lambda: b.send("awaiting", {"peer": ctx.peer_of[b.role]}))
    waiting = (bool(wa.get("waiting")), bool(wb.get("waiting")))
    ctx.check("paired: exactly one side chooses what to sync, the other waits", waiting.count(True) == 1,
              f"A waits={waiting[0]}, B waits={waiting[1]}", b.label, "awaiting")
    if not code_pairing:
        ctx.check("paired: the device that showed the QR proposes, the scanner waits", waiting == (False, True),
                  f"A waits={waiting[0]}, B waits={waiting[1]}", b.label, "awaiting")
    ctx.proposer = a if not waiting[0] else b
    foreground_check(ctx, "paired", "peers")


def foreground_check(ctx: Ctx, when: str, step: str):
    """While the step test drives the app it stays in the foreground: no Android side may have logged `lifecycle
    event=background` (ProcessLifecycleOwner ON_STOP, which closes the listener and stops sync) before the scenario
    ends; the only expected one is when the instrumentation finishes, after the last step. (The macOS app resigns
    active whenever another app takes the focus, which the UI test runner can cause: not checked there.)"""
    for side in (ctx.a, ctx.b):
        if platform_of(side.role) != "android":
            continue
        log = side.diagnostics()
        ctx.check(f"{when}: {side.role} stays in the foreground", "lifecycle event=background" not in log,
                  "the app went to the background (sync stopped)", side.label, step, soft=True)


# Starting content. Titles carry the side so «Different libraries» is visible in the databases.
def seeds(app: str) -> dict:
    if app == "libreta":
        return {
            "shared": "E2E Cuaderno",
            "a": {"ops": [["new", "notebook", "E2E Cuaderno", "--pages", "1"],
                          ["new", "text", "E2E Cuaderno", "Primera nota desde A"]]},
            "b": {"ops": [["new", "notebook", "E2E Solo B"], ["new", "text", "E2E Solo B", "Nota local de B"]]},
            "a_only": [], "b_only": ["E2E Solo B"],
        }
    return {
        "shared": "E2E Tesis",
        "a": {"ops": [["board", "new", "E2E Tesis"], ["add", "note", "E2E Tesis", "Idea inicial"],
                      ["add", "note", "E2E Tesis", "Segunda idea"],
                      ["board", "new", "E2E Capítulo", "--parent", "E2E Tesis"], ["add", "note", "E2E Capítulo", "Borrador"],
                      ["board", "new", "E2E Archivo"], ["add", "note", "E2E Archivo", "Nota privada"]]},
        "b": {"ops": [["board", "new", "E2E Solo B"], ["add", "note", "E2E Solo B", "Nota local de B"]]},
        "a_only": ["E2E Archivo"], "b_only": ["E2E Solo B"],
    }


def edits(app: str, side: str, n: int) -> list[list[str]]:
    if app == "libreta":
        return [["new", "page", "E2E Cuaderno"], ["new", "text", "E2E Cuaderno", f"Edición {n} desde {side}"],
                ["new", "stroke", "E2E Cuaderno", "--random", "1", "--seed", str(n)]]
    # Cards are referenced by title (their first line), so edits keep it.
    return [["edit", "E2E Tesis#Idea inicial", "--text", f"Idea inicial\nEdición {n} desde {side}"],
            ["add", "note", "E2E Tesis", f"Nota {n} desde {side}"],
            ["connect", "E2E Tesis#Segunda idea", f"E2E Tesis#Nota {n} desde {side}", "--label", f"flecha {n}"]]


def scenario(ctx: Ctx):
    app = ctx.app.name
    s = seeds(app)
    shared = s["shared"]
    a, b = ctx.a, ctx.b
    seed(ctx, a, s["a"])
    seed(ctx, b, s["b"])
    pair(ctx)
    if ctx.inject == "wrong-pin":
        return  # pairing must have failed before this point
    offered = a.send("offer", {"peer": ctx.peer_of[a.role], "title": shared})
    if not capacity_checks(ctx, offered):
        return  # the low-space case ends here: nothing may be approved
    accepted = b.send("accept", {"peer": ctx.peer_of[b.role], "title": shared}, ctx.timeout)
    if not capacity_checks(ctx, accepted, b, "accept"):
        return
    both(lambda: a.send("waitUpToDate", {"peer": ctx.peer_of[a.role]}, ctx.timeout),
         lambda: b.send("waitUpToDate", {"peer": ctx.peer_of[b.role]}, ctx.timeout))
    titles = [shared] + (["E2E Capítulo"] if app == "lienzo" else [])
    dbs = verify_same(ctx, "first-sync", titles)
    lib_a, lib_b = library_titles(dbs[a.role], app), library_titles(dbs[b.role], app)
    ctx.check("different libraries: B's own content stays on B", all(t in lib_b and t not in lib_a for t in s["b_only"]),
              f"A={lib_a} B={lib_b}", b.label, "first-sync")
    ctx.check("different libraries: unselected content stays on A", all(t not in lib_b for t in s["a_only"]),
              f"B={lib_b}", b.label, "first-sync")
    cli_checks(ctx, dbs, shared)
    foreground_check(ctx, "first-sync", "first-sync")

    edit(ctx, a, edits(app, "A", 1), "edit-a")
    sync_round(ctx, a, "a-to-b")
    verify_same(ctx, "edit-on-a", titles)
    edit(ctx, b, edits(app, "B", 2), "edit-b")
    sync_round(ctx, b, "b-to-a")
    verify_same(ctx, "edit-on-b", titles)

    repeat = sync_round(ctx, a, "repeat")
    if repeat is None:
        ctx.note("repeat moves zero document bytes", "blocked",
                 "the controller logged no 'sync session … bytesIn= bytesOut=' line (diagnostics counter)")
    else:
        ctx.check("repeat moves zero document bytes", repeat == 0, f"{repeat} bytes", a.label, "repeat")

    big_pdf_scenario(ctx)
    pause_scenario(ctx, titles)

    if app == "lienzo":
        lienzo_scenarios(ctx, titles)
        trash_scenario(ctx, titles)
    else:
        libreta_folder_scenario(ctx)

    conflict_scenario(ctx)
    revoke_scenario(ctx, shared)


def chain_scenario(ab: Ctx, bc: Ctx):
    """A → B → C then C → A: A shares its document with B; B, paired with C as well (A and C never pair), shares it
    onward with its own grant; C edits it and the edit travels back to A through B. Both libraries of each pair must
    agree after every hop, and A must end up with C's edit."""
    app = ab.app.name
    s = seeds(app)
    shared = s["shared"]
    a, b, c = ab.a, ab.b, bc.b
    titles = [shared] + (["E2E Capítulo"] if app == "lienzo" else [])
    seed(ab, a, s["a"])
    pair(ab)
    ab.check("chain: A offers to B", not a.send("offer", {"peer": ab.peer_of[a.role], "title": shared}).get("blocked"),
             "approval blocked", a.label, "offer")
    b.send("accept", {"peer": ab.peer_of[b.role], "title": shared}, ab.timeout)
    both(lambda: a.send("waitUpToDate", {"peer": ab.peer_of[a.role]}, ab.timeout),
         lambda: b.send("waitUpToDate", {"peer": ab.peer_of[b.role]}, ab.timeout))
    verify_same(ab, "chain-a-to-b", titles)

    pair(bc, known={b.role: {ab.peer_of[b.role]}})
    bc.check("chain: B offers A's document to C", not b.send("offer", {"peer": bc.peer_of[b.role], "title": shared}).get("blocked"),
             "approval blocked", b.label, "offer")
    c.send("accept", {"peer": bc.peer_of[c.role], "title": shared}, bc.timeout)
    both(lambda: b.send("waitUpToDate", {"peer": bc.peer_of[b.role]}, bc.timeout),
         lambda: c.send("waitUpToDate", {"peer": bc.peer_of[c.role]}, bc.timeout))
    verify_same(bc, "chain-b-to-c", titles)
    pins_a = a.send("peers").get("pins", [])
    ab.check("chain: A and C never paired", pins_a == [ab.peer_of[a.role]], f"A lists {len(pins_a)} devices", a.label, "peers")

    edit(bc, c, edits(app, "C", 7), "chain-edit-c")
    sync_round(bc, c, "chain-c-to-b")
    verify_same(bc, "chain-c-to-b", titles)
    sync_round(ab, b, "chain-b-to-a")
    dbs = verify_same(ab, "chain-b-to-a", titles)
    on_c = c.copy_db(ab.artifacts / "db" / "chain-final" / f"{c.role}.sqlite")
    for t in titles:
        sa, sc = summarize(app, dbs[a.role], t), summarize(app, on_c, t)
        ab.check(f"chain: C's edit of «{t}» reached A through B", sa is not None and sa == sc,
                 f"A={_short(sa)} C={_short(sc)}", a.label, "chain-b-to-a", soft=True)


CONFLICT_TITLE = "E2E Conflicto"


def conflict_ops(app: str, side: str, n: int) -> list[list[str]]:
    """The offline edit each side makes to the conflict document (both sides change the same document)."""
    if app == "libreta":
        return [["new", "text", CONFLICT_TITLE, f"Versión {n} desde {side}"]]
    return [["add", "note", CONFLICT_TITLE, f"Versión {n} desde {side}"]]


def conflict_seed_ops(app: str) -> list[list[str]]:
    if app == "libreta":
        return [["new", "notebook", CONFLICT_TITLE], ["new", "text", CONFLICT_TITLE, "Base del conflicto"]]
    return [["board", "new", CONFLICT_TITLE], ["add", "note", CONFLICT_TITLE, "Base del conflicto"]]


def open_reviews(db: Path) -> int:
    """Open «Revisar versiones» rows in a copied library (0 when the sync tables are absent)."""
    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
    try:
        return con.execute("SELECT COUNT(*) FROM mochila_sync_reviews WHERE state != 'resolved'").fetchone()[0]
    except sqlite3.OperationalError:
        return 0
    finally:
        con.close()


def conflict_scenario(ctx: Ctx):
    """PRD «Offline conflict»: a document both sides have is edited on both while A is paused; after «Reanudar» the
    round opens «Revisar versiones» on both devices and neither copy moves. The review survives a restart of both apps
    (the review rows in the database and the row on the sync screen). An Android side is restarted by the orchestrator
    (AdbSide._relaunch: end the session, `am force-stop`, a new instrumentation session on the same library)."""
    a, b = ctx.a, ctx.b
    app, t = ctx.app.name, CONFLICT_TITLE
    edit(ctx, a, conflict_seed_ops(app), "conflict-seed")
    offered = a.send("offer", {"peer": ctx.peer_of[a.role], "title": t})
    if offered.get("blocked"):
        ctx.check("offline conflict: the document is shared", False, f"approval blocked: {offered.get('capacity')}",
                  a.label, "offer", soft=True)
        return
    b.send("accept", {"peer": ctx.peer_of[b.role], "title": t}, ctx.timeout)
    both(lambda: a.send("waitUpToDate", {"peer": ctx.peer_of[a.role]}, ctx.timeout),
         lambda: b.send("waitUpToDate", {"peer": ctx.peer_of[b.role]}, ctx.timeout))
    verify_same(ctx, "conflict-base", [t])

    a.send("pause", {"peer": ctx.peer_of[a.role], "paused": True})
    edit(ctx, a, conflict_ops(app, "A", 5), "conflict-edit-a")
    edit(ctx, b, conflict_ops(app, "B", 6), "conflict-edit-b")
    offline = checkpoint(ctx, "conflict-offline")
    a.send("pause", {"peer": ctx.peer_of[a.role], "paused": False})
    a.send("syncNow", {"peer": ctx.peer_of[a.role]})

    # A divergent round never reaches «Al día» for that document: poll the copied databases for the reviews instead.
    poll = ctx.artifacts / "db" / "conflict-poll"
    deadline = time.monotonic() + ctx.timeout
    counts: dict[str, int] = {}
    while True:
        counts = {s.role: open_reviews(s.copy_db(poll / f"{s.role}.sqlite")) for s in (a, b)}
        if all(counts.values()) or time.monotonic() > deadline:
            break
        time.sleep(1 if isinstance(a, FakeSide) else 5)
    shutil.rmtree(poll, ignore_errors=True)
    opened = checkpoint(ctx, "conflict-review")
    for side in (a, b):
        x = side.label[0]
        ctx.check(f"offline conflict: «Revisar versiones» opens on {x}", counts[side.role] > 0,
                  "no open review in the library", side.label, "conflict-review", soft=True)
        ctx.check(f"offline conflict: {x}'s copy does not move until a choice is made",
                  summarize(app, offline[side.role], t) == summarize(app, opened[side.role], t),
                  f"{x}'s copy changed", side.label, "conflict-review", soft=True)
    review_rows(ctx, "listed")

    for side in (a, b):
        x = side.label[0]
        r = side.send("relaunch", {}, ctx.timeout)
        if r.get("skipped"):
            ctx.note(f"offline conflict: {x} restarts", "skipped", str(r["skipped"]))
    restarted = checkpoint(ctx, "conflict-restarted")
    for side in (a, b):
        x = side.label[0]
        ctx.check(f"offline conflict: the review on {x} survives a restart", open_reviews(restarted[side.role]) > 0,
                  "no open review after the restart", side.label, "conflict-restarted", soft=True)
    review_rows(ctx, "listed after a restart")
    resolve_review(ctx, offline)


REVIEW_CHOICE_LABEL = {"mine": "mi versión", "theirs": "la otra versión", "both": "conservar ambas"}


def resolve_review(ctx: Ctx, offline: dict[str, Path]):
    """PRD «Two-way edits»: on A, «Revisar versiones» → a version → «Aplicar decisión» (A's own version in direction ab,
    the other device's in ba, so every pair covers both). The decision reaches B: both libraries hold the chosen version,
    no review stays open on either side, and that holds across a restart. A failure here is recorded and the revocation
    checks still run."""
    a, b = ctx.a, ctx.b
    app, t = ctx.app.name, CONFLICT_TITLE
    choice = "mine" if ctx.direction == "ab" else "theirs"
    label = REVIEW_CHOICE_LABEL[choice]
    chosen = summarize(app, offline[(a if choice == "mine" else b).role], t)
    try:
        r = a.send("resolve", {"peer": ctx.peer_of[a.role], "title": t, "choice": choice}, ctx.timeout)
        ctx.check(f"review: A applies «{label}»", bool(r.get("resolved")), json.dumps(r, ensure_ascii=False), a.label,
                  "resolve", soft=True)
        sync_round(ctx, a, "review-resolved")
    except HarnessError as e:
        ctx.check(f"review: A applies «{label}» and both sides reach «Al día»", False, str(e), e.device or a.label,
                  e.step or "resolve", soft=True)
        return
    for stage in ("resolved", "resolved-restarted"):
        if stage == "resolved-restarted":
            for side in (a, b):
                r = side.send("relaunch", {}, ctx.timeout)
                if r.get("skipped"):
                    ctx.note(f"review: {side.label[0]} restarts after the decision", "skipped", str(r["skipped"]))
        dbs = verify_same(ctx, f"review-{stage}", [t])
        when = " after a restart" if stage.endswith("restarted") else ""
        for side in (a, b):
            x = side.label[0]
            got = summarize(app, dbs[side.role], t)
            ctx.check(f"review: {x} holds «{label}» chosen on A{when}", got == chosen,
                      f"{x}={_short(got)} chosen={_short(chosen)}", side.label, f"review-{stage}", soft=True)
            ctx.check(f"review: no open review on {x}{when}", open_reviews(dbs[side.role]) == 0,
                      f"{open_reviews(dbs[side.role])} open", side.label, f"review-{stage}", soft=True)


def review_rows(ctx: Ctx, what: str):
    """Each side's sync screen lists a «Revisar versiones» row for the conflict document."""
    for side in (ctx.a, ctx.b):
        x = side.label[0]
        titles = side.send("reviews", {"peer": ctx.peer_of[side.role]}, ctx.timeout).get("titles", [])
        ctx.check(f"offline conflict: «Revisar versiones» {what} on {x}", any(CONFLICT_TITLE in s for s in titles),
                  f"review rows: {titles}", side.label, "reviews", soft=True)


def revoke_scenario(ctx: Ctx, shared: str):
    """Revocation from either end: the receiving side (B) revokes in direction ab and the offering side (A) in ba, so
    every pair covers both. The other side then edits the document; the revoker's copy must not change."""
    app = ctx.app.name
    revoker, other = (ctx.b, ctx.a) if ctx.direction == "ab" else (ctx.a, ctx.b)
    r, o = revoker.label[0], other.label[0]
    revoker.send("revoke", {"peer": ctx.peer_of[revoker.role], "title": shared}, ctx.timeout)
    before = checkpoint(ctx, "revoked")[revoker.role]
    edit(ctx, other, edits(app, o, 3), "edit-after-revoke")
    # With nothing shared any more the other side may offer no «Sincronizar ahora» at all: a pass of its own.
    if other.send("syncNow", {"peer": ctx.peer_of[other.role], "optional": True}).get("skipped"):
        ctx.note(f"revoked by {r}: {o} offers no «Sincronizar ahora»", "pass", "")
    else:
        other.send("waitUpToDate", {"peer": ctx.peer_of[other.role], "allowPending": True}, ctx.timeout)
    after = checkpoint(ctx, "after-revoke")[revoker.role]
    ctx.check(f"revoked by {r}: {r} unchanged after {o} edits", summarize(app, before, shared) == summarize(app, after, shared),
              f"{r}'s copy changed", revoker.label, "after-revoke")


FREE_MB_RE = re.compile(r"\bLibres (\d+) MB\b")


def capacity_checks(ctx: Ctx, offered: dict, side: Side | None = None, step: str = "offer") -> bool:
    """«Qué sincronizar» shows the space needed and free on both devices before approval (PRD storage case); with
    `--free-mb N` the offering device must report exactly N MB free (the Debug override took effect). The offer step
    does not approve when a device lacks space («Sin espacio») and answers `blocked`; that is expected only with a
    `--free-mb` too small for the document. The same holds for the approving device (B, step `accept`), whose checks
    carry « on B». Returns whether the scenario can go on."""
    side = side or ctx.a
    on = "" if side is ctx.a else " on B"
    capacity = offered.get("capacity") or []
    ctx.check(f"capacity shown before approval{on}", any(c.get("text") for c in capacity),
              f"capacity lines: {capacity}", side.label, step, soft=True)
    if ctx.free_mb:
        shown = [int(m.group(1)) for c in capacity for m in [FREE_MB_RE.search(c.get("text") or "")] if m]
        ctx.check(f"free space override shown ({ctx.free_mb} MB){on}", int(ctx.free_mb) in shown,
                  f"free MB shown: {shown}", side.label, step, soft=True)
    if not offered.get("blocked"):
        return True
    ctx.check(f"low space blocks approval («Sin espacio»){on}", bool(ctx.free_mb),
              f"approval blocked without a --free-mb override: {capacity}", side.label, step)
    return False


BIG_PDF_TITLE = "E2E PDF grande"


def make_pdf(path: Path, size: int):
    """A valid one-page PDF padded to about `size` bytes with an unreferenced random stream (as libreta/scripts/sync-perf.sh)."""
    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets: list[int] = []

    def obj(body: bytes):
        offsets.append(len(out))
        out.extend(b"%d 0 obj\n" % len(offsets) + body + b"\nendobj\n")

    content = b"0 0 m 200 200 l S"
    obj(b"<< /Type /Catalog /Pages 2 0 R >>")
    obj(b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    obj(b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R >>")
    obj(b"<< /Length %d >>\nstream\n" % len(content) + content + b"\nendstream")
    pad = max(0, size - 600)
    obj(b"<< /Length %d >>\nstream\n" % pad + os.urandom(pad) + b"\nendstream")
    xref = len(out)
    table = "xref\n0 %d\n0000000000 65535 f \n" % (len(offsets) + 1) + "".join("%010d 00000 n \n" % o for o in offsets)
    table += "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(offsets) + 1, xref)
    out.extend(table.encode())
    path.write_bytes(bytes(out))


def big_pdf_scenario(ctx: Ctx):
    """PRD: one stroke on a notebook with a large PDF background moves no PDF bytes. A imports a generated PDF of
    `--big-pdf-mb` (host CLI), offers it, B approves; once both have it, one stroke on A travels in a round whose
    document bytes stay far below the PDF's size."""
    a, b = ctx.a, ctx.b
    name = "big PDF: one stroke moves no PDF bytes"
    if ctx.app.name != "libreta" or not ctx.big_pdf_mb:
        return
    if not a.edits_on_host:
        ctx.note(name, "skipped", "the PDF import runs through the host CLI (A is Android)")
        return
    size = ctx.big_pdf_mb * 1_000_000
    pdf = ctx.artifacts / f"{BIG_PDF_TITLE}.pdf"
    make_pdf(pdf, size)
    try:
        a.cli("import", str(pdf))
    finally:
        pdf.unlink(missing_ok=True)
    offered = a.send("offer", {"peer": ctx.peer_of[a.role], "title": BIG_PDF_TITLE, "reduce": True})
    if offered.get("blocked"):
        # PRD «Temporary storage»: the PDF does not fit (expected only under --free-mb). The driver unticked it again
        # («reduce the selection and retry»), read whether approval came back, and cancelled the draft, so the next
        # offer starts from the saved selection.
        ctx.check("big PDF: low space blocks approval («Sin espacio»)", bool(ctx.free_mb),
                  f"approval blocked without a --free-mb override: {offered.get('capacity')}", a.label, "offer")
        reduced = offered.get("reduced")
        if reduced is None:
            ctx.note("big PDF: reducing the selection allows approval again", "skipped",
                     f"the {a.platform} driver does not reduce a blocked selection")
        else:
            ctx.check("big PDF: reducing the selection allows approval again", not reduced.get("blocked"),
                      f"still blocked after unticking the PDF: {reduced.get('capacity')}", a.label, "offer")
        ctx.note(name, "skipped", f"the {ctx.big_pdf_mb} MB PDF does not fit in --free-mb {ctx.free_mb}")
        return
    b.send("accept", {"peer": ctx.peer_of[b.role], "title": BIG_PDF_TITLE}, ctx.timeout)
    both(lambda: a.send("waitUpToDate", {"peer": ctx.peer_of[a.role]}, ctx.timeout),
         lambda: b.send("waitUpToDate", {"peer": ctx.peer_of[b.role]}, ctx.timeout))
    verify_same(ctx, "big-pdf", [BIG_PDF_TITLE])
    edit(ctx, a, [["new", "stroke", BIG_PDF_TITLE, "--random", "1", "--seed", "7"]], "big-pdf-stroke")
    moved = sync_round(ctx, a, "big-pdf-stroke")
    verify_same(ctx, "big-pdf-stroke", [BIG_PDF_TITLE])
    if moved is None:
        ctx.note(name, "blocked", "the controller logged no 'sync session … bytesIn= bytesOut=' line (diagnostics counter)")
    else:
        ctx.check(name, moved < size // 10, f"{moved} bytes for one stroke on a {size}-byte PDF", a.label,
                  "big-pdf-stroke", soft=True)


def session_lines(text: str) -> int:
    return len(DOC_BYTES_RE.findall(text))


def pause_scenario(ctx: Ctx, titles: list[str]):
    """«Pausar» on A: an edit on A does not travel while paused (B unchanged, no new session in either diagnostics);
    after «Reanudar» a round brings both sides together again."""
    a, b = ctx.a, ctx.b
    a.send("pause", {"peer": ctx.peer_of[a.role], "paused": True})
    before = checkpoint(ctx, "paused")[b.role]
    sessions = session_lines(a.diagnostics()) + session_lines(b.diagnostics())
    edit(ctx, a, edits(ctx.app.name, "A", 4), "edit-while-paused")
    time.sleep(ctx.pause_wait)
    after = checkpoint(ctx, "paused-after-edit")[b.role]
    ctx.check("paused: an edit on A does not reach B",
              all(summarize(ctx.app.name, before, t) == summarize(ctx.app.name, after, t) for t in titles),
              "B's copy changed while A was paused", b.label, "paused", soft=True)
    now = session_lines(a.diagnostics()) + session_lines(b.diagnostics())
    ctx.check("paused: no sync session while paused", now == sessions, f"{now - sessions} session(s)", a.label,
              "paused", soft=True)
    a.send("pause", {"peer": ctx.peer_of[a.role], "paused": False})
    sync_round(ctx, a, "resumed")
    verify_same(ctx, "resumed", titles)


def lienzo_scenarios(ctx: Ctx, titles: list[str]):
    a, b = ctx.a, ctx.b
    # An agent batch on a board with permission «confirm» stays pending on A and must not travel until accepted.
    if a.edits_on_host:
        a.cli("board", "permission", "E2E Tesis", "confirm", "--actor", "user")
        a.cli("add", "note", "E2E Tesis", "Propuesta del agente", "--actor", "claude")
        sync_round(ctx, a, "pending-batch")
        dbs = checkpoint(ctx, "pending-batch")
        ctx.check("pending agent batch not propagated", not db_contains_text(dbs[b.role], "Propuesta del agente"),
                  "B received the pending note", b.label, "pending-batch")
        pending = json.loads(a.cli("batches", "--status", "pending", "--format", "json") or "[]")
        batches = pending if isinstance(pending, list) else pending.get("batches", [])
        ctx.check("pending batch listed on A", len(batches) >= 1, f"{len(batches)} pending", a.label, "pending-batch")
        a.cli("accept", str(batches[0].get("id")), "--actor", "user")
        a.cli("board", "permission", "E2E Tesis", "free", "--actor", "user")
        sync_round(ctx, a, "accepted-batch")
        dbs = verify_same(ctx, "accepted-batch", titles)
        ctx.check("accepted agent batch propagated", db_contains_text(dbs[b.role], "Propuesta del agente"),
                  "B lacks the accepted note", b.label, "accepted-batch")
    else:
        ctx.note("pending agent batch", "skipped", "the agent CLI/MCP runs on the Mac side only (A is Android)")
    # Move a selected child board into an unselected parent: the receiver sees a scope exit, keeps the child detached
    # with a notice, and never learns the destination's title.
    edit(ctx, a, [["mv", "E2E Capítulo", "--parent", "E2E Archivo"]], "move-out")
    sync_round(ctx, a, "move-out")
    dbs = checkpoint(ctx, "move-out")
    write_summaries(ctx, dbs, ["E2E Capítulo", "E2E Tesis"])
    child = lienzo_summary(dbs[b.role], "E2E Capítulo")
    ctx.check("scope exit: B keeps the detached child", child is not None and child["parent"] in (None, "<missing>"),
              f"B child={child and child['parent']}", b.label, "move-out")
    ctx.check("scope exit: destination title absent from B's database", not db_contains_text(dbs[b.role], "E2E Archivo"),
              "«E2E Archivo» found in B's DB", b.label, "move-out")
    ctx.check("scope exit: destination title absent from B's diagnostics", "E2E Archivo" not in b.diagnostics(),
              "«E2E Archivo» found in diagnostics", b.label, "move-out")
    ctx.check("scope exit: B stored the exit head behind «… salió de la selección» (sync.detached.<doc>)",
              has_scope_exit(dbs[b.role], "E2E Capítulo"), "no exit head for the child on B", b.label, "move-out")
    shown = b.send("screenshot", {"name": "detached-notice", "title": "E2E Capítulo"})
    if "notice" in shown:
        ctx.check("scope exit: B shows the «Fuera de la selección» notice", bool(shown["notice"]),
                  "no sync.detached notice naming «E2E Capítulo» on screen", b.label, "move-out")
    else:
        ctx.note("scope exit: B shows the notice", "skipped", f"the {b.platform} driver does not read notices")
    tesis = lienzo_summary(dbs[b.role], "E2E Tesis")
    ctx.check("scope exit: the child left the selected parent on B", tesis is not None and "E2E Capítulo" not in tesis["children"],
              f"children={tesis and tesis['children']}", b.label, "move-out")


FOLDER, SUBFOLDER, PLACED = "E2E Carpeta", "E2E Subcarpeta", "E2E Ubicado"


def libreta_folder_scenario(ctx: Ctx):
    """Runs _libreta_folder_scenario; a failed step (e.g. a round that never reaches «Al día») is recorded and the
    offline conflict, the decision and the revocation still run."""
    try:
        _libreta_folder_scenario(ctx)
    except HarnessError as e:
        ctx.check("folders: shared, moved, deleted and restored on both sides", False, str(e), e.device or ctx.b.label,
                  e.step or "folders", soft=True)


def _libreta_folder_scenario(ctx: Ctx):
    """RFC «Adapter obligations» (folders and placement), WIRE «Placement» and PRD «Deletion and recovery» for Libreta
    (MANUAL-DEVICE-TESTS 12): A shares a folder with a subfolder and a notebook inside; both libraries must place them
    the same way. A then moves the notebook up one level, the move must reach B; A deletes it, B must hold it in its
    «Papelera» (not lose it); B restores it and the next round brings it back to A, in its folder, with its content.
    Edits run on the host CLI (`new folder`, `mv`, `rm`, `restore`) or, on Android, through LibretaE2EOps."""
    a, b = ctx.a, ctx.b
    edit(ctx, a, [["new", "folder", FOLDER], ["new", "folder", SUBFOLDER, "--parent", FOLDER],
                  ["new", "notebook", PLACED, "--folder", SUBFOLDER], ["new", "text", PLACED, "Nota en la carpeta"]],
         "folder-seed")
    offered = a.send("offer", {"peer": ctx.peer_of[a.role], "title": FOLDER})
    if offered.get("blocked"):
        ctx.check("folders: the folder is shared", False, f"approval blocked: {offered.get('capacity')}", a.label, "offer",
                  soft=True)
        return
    b.send("accept", {"peer": ctx.peer_of[b.role], "title": FOLDER}, ctx.timeout)
    both(lambda: a.send("waitUpToDate", {"peer": ctx.peer_of[a.role]}, ctx.timeout),
         lambda: b.send("waitUpToDate", {"peer": ctx.peer_of[b.role]}, ctx.timeout))
    names = [FOLDER, SUBFOLDER, PLACED]

    def placement(label: str, want: dict) -> dict[str, Path]:
        dbs = verify_same(ctx, label, [PLACED])
        for side in (a, b):
            got = libreta_placement(dbs[side.role], names)
            ctx.check(f"{label}: folders and notebook placed as on A on {side.label[0]}", got == want, json.dumps(got, ensure_ascii=False),
                      side.label, label, soft=True)
        return dbs

    placement("folder-shared", {FOLDER: None, SUBFOLDER: FOLDER, PLACED: SUBFOLDER})
    edit(ctx, a, [["mv", PLACED, "--folder", FOLDER]], "folder-move")
    sync_round(ctx, a, "folder-move")
    placement("folder-move", {FOLDER: None, SUBFOLDER: FOLDER, PLACED: FOLDER})

    edit(ctx, a, [["rm", PLACED]], "folder-delete")
    sync_round(ctx, a, "folder-delete")
    dbs = checkpoint(ctx, "folder-delete")
    write_summaries(ctx, dbs, [PLACED])
    ctx.check("deletion: the notebook left both libraries",
              summarize(ctx.app.name, dbs[a.role], PLACED) is None and summarize(ctx.app.name, dbs[b.role], PLACED) is None,
              f"A={_short(summarize(ctx.app.name, dbs[a.role], PLACED))} B={_short(summarize(ctx.app.name, dbs[b.role], PLACED))}",
              b.label, "folder-delete", soft=True)
    in_trash = trashed_notebook(dbs[b.role], PLACED)
    ctx.check("deletion: B keeps the notebook in «Papelera»", in_trash, "no trashed notebook on B", b.label, "folder-delete",
              soft=True)
    if not in_trash:
        return
    edit(ctx, b, [["restore", PLACED]], "folder-restore")
    sync_round(ctx, b, "folder-restore")
    dbs = placement("folder-restore", {FOLDER: None, SUBFOLDER: FOLDER, PLACED: FOLDER})
    texts = (summarize(ctx.app.name, dbs[a.role], PLACED) or {}).get("pages")
    ctx.check("restore: the notebook is back on A", texts is not None, "no live notebook on A", a.label, "folder-restore",
              soft=True)


TRASH_TITLE = "E2E Borrador"


def trashed_board(db_path: Path, title: str) -> str | None:
    """The local ID of the board `title` while it sits unrestored in Lienzo's «Papelera» (`trash`), else None."""
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = db.execute("SELECT entity_id FROM trash WHERE entity = 'board' AND title = ? AND restored_at IS NULL "
                         "AND purged_at IS NULL ORDER BY deleted_at DESC LIMIT 1", (title,)).fetchone()
        return row[0] if row else None
    finally:
        db.close()


def trash_scenario(ctx: Ctx, titles: list[str]):
    """PRD «Deletion and recovery» (MANUAL-DEVICE-TESTS 12, Lienzo): a selected child board deleted on A arrives on B
    as a deletion into «Papelera» (recoverable, not gone); restoring it on B syncs the board back to A. Edits run on the
    host CLI (`board rm`, `trash restore`) or, on Android, through LienzoE2EOps in the app process."""
    a, b = ctx.a, ctx.b
    t = TRASH_TITLE
    edit(ctx, a, [["board", "new", t, "--parent", titles[0]], ["add", "note", t, "Nota para la papelera"]], "trash-seed")
    sync_round(ctx, a, "trash-seed")
    verify_same(ctx, "trash-seed", [t])
    edit(ctx, a, [["board", "rm", t]], "trash-delete")
    sync_round(ctx, a, "trash-delete")
    dbs = checkpoint(ctx, "trash-delete")
    write_summaries(ctx, dbs, [t])
    ctx.check("deletion: the board left both libraries",
              summarize(ctx.app.name, dbs[a.role], t) is None and summarize(ctx.app.name, dbs[b.role], t) is None,
              f"A={_short(summarize(ctx.app.name, dbs[a.role], t))} B={_short(summarize(ctx.app.name, dbs[b.role], t))}",
              b.label, "trash-delete", soft=True)
    local = trashed_board(dbs[b.role], t)
    ctx.check("deletion: B keeps the board in «Papelera»", local is not None, "no unrestored trash entry on B",
              b.label, "trash-delete", soft=True)
    if local is None:
        return
    edit(ctx, b, [["trash", "restore", local]], "trash-restore")
    sync_round(ctx, b, "trash-restore")
    dbs = verify_same(ctx, "trash-restore", [t] + titles[:1])
    ctx.check("restore: the board is back on A with its card", (summarize(ctx.app.name, dbs[a.role], t) or {}).get("texts")
              == ["Nota para la papelera"], f"A={summarize(ctx.app.name, dbs[a.role], t)}", a.label, "trash-restore",
              soft=True)


# ---------------------------------------------------------------------------------------------------------------------
# Fake world (`--driver fake`): devices simulated in-process, real SQLite libraries in the apps' schema subset


FAKE_SCHEMA = {
    "libreta": """
        CREATE TABLE folders (id TEXT PRIMARY KEY, title TEXT, deleted_at INTEGER, parent_id TEXT);
        CREATE TABLE notebooks (id TEXT PRIMARY KEY, title TEXT NOT NULL, deleted_at INTEGER, folder_id TEXT);
        CREATE TABLE pages (id TEXT PRIMARY KEY, notebook_id TEXT, sort_key TEXT, deleted_at INTEGER);
        CREATE TABLE elements (id TEXT PRIMARY KEY, page_id TEXT, kind TEXT, data_json TEXT, stroke_blob BLOB);
        CREATE TABLE mochila_sync_reviews (id TEXT PRIMARY KEY, doc TEXT, state TEXT);
    """,
    "lienzo": """
        CREATE TABLE boards (id TEXT PRIMARY KEY, title TEXT NOT NULL, parent_id TEXT, deleted INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE items (id TEXT PRIMARY KEY, board_id TEXT, kind TEXT, content TEXT, color TEXT,
                            deleted INTEGER NOT NULL DEFAULT 0, batch TEXT);
        CREATE TABLE connections (id TEXT PRIMARY KEY, board_id TEXT, label TEXT, deleted INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE batches (id TEXT PRIMARY KEY, status TEXT);
        CREATE TABLE notices (doc TEXT);
        CREATE TABLE mochila_sync_reviews (id TEXT PRIMARY KEY, doc TEXT, state TEXT);
        CREATE TABLE trash (id TEXT PRIMARY KEY, entity TEXT, entity_id TEXT, title TEXT, deleted_at INTEGER,
                            restored_at INTEGER, purged_at INTEGER);
    """,
}


class FakeWorld:
    """Just enough of two apps for the orchestrator: libraries as SQLite (the summaries read them like real ones),
    pairing with pins, grants, rounds that copy granted documents, revocation, and the lienzo move/pending rules."""

    accept_blocked = False  # tests: only the approving side is short of space
    closes_remote_reviews = True  # tests: False models a decision that never closes the other device's review
    opens_reviews = True  # tests: False models an engine that lets one side's edit win a divergence

    def __init__(self, app: str, root: Path):
        self.app = app
        self.root = root
        self.devices: dict[str, FakeDevice] = {}
        self.lock = threading.RLock()
        self.cond = threading.Condition(self.lock)
        self.ids = 0
        self.code_pairing = True  # like the apps: code (SAS) pairing is on everywhere since 2026-12-17
        self.revoked_hides_sync_now = True  # like the Apple status screen once nothing is shared

    def identity(self, role: str) -> str:
        """The key a fake device derives its pin from (tests make two roles share one to model cloned emulators)."""
        return role

    def new_id(self) -> str:
        with self.lock:
            self.ids += 1
            return f"id{self.ids:06d}"


class FakeDevice:
    def __init__(self, world: FakeWorld, role: str):
        self.world, self.role = world, role
        self.pin = hashlib.sha256(f"pin:{world.identity(role)}".encode()).hexdigest()
        self.db_path = world.root / f"{role}.sqlite"
        db = sqlite3.connect(self.db_path)
        db.executescript(FAKE_SCHEMA[world.app])
        db.commit()
        db.close()
        self.enabled = False
        self.peers: dict[str, str] = {}  # pin -> state (pending|paired)
        self.pairing: dict | None = None
        self.grants: dict[str, set[str]] = {}  # peer pin -> titles this device offers
        self.approved: dict[str, bool] = {}
        self.diag: list[str] = []
        self.shown_qr: str | None = None
        self.edited: dict[str, str] = {}  # title -> stamp of the last local or received change
        self.sent: dict[str, set[str]] = {}  # peer pin -> documents in the peer's scope
        self.assets: set[str] = set()  # content-addressed blobs held (PDF backgrounds travel once)
        self.dialable: set[str] = set()  # peer pins this device can dial (the QR it scanned, or the e2e peer hint)
        self.base: dict[tuple[str, str], str] = {}  # (peer pin, title) -> the stamp both sides last agreed on
        # Peers whose first proposal this device waits for: like SyncController, the pairing initiator (the scanner,
        # or the lower pin in code pairing) waits and the other side proposes.
        self.awaiting: set[str] = set()
        world.devices[role] = self

    def db(self) -> sqlite3.Connection:
        return sqlite3.connect(self.db_path)

    # -- content (the CLI subset the scenarios use)
    def apply(self, op: list[str]):
        w = self.world
        db = self.db()
        try:
            if w.app == "libreta":
                self._libreta(db, op)
            else:
                self._lienzo(db, op)
            db.commit()
        finally:
            db.close()
        # A deletion is not an edit of the document's content (`rm`, `board rm`): the round sends it as a removal.
        if op[0] not in ("batches", "accept", "board", "rm") or op[:2] == ["board", "new"]:
            stamp = w.new_id()
            titles = [Path(op[1]).stem] if op[0] == "import" else [x.partition("#")[0] for x in op[1:] if x.startswith("E2E")]
            for title in titles:
                self.edited[title] = stamp

    def reviewing(self, title: str) -> bool:
        db = self.db()
        try:
            return db.execute("SELECT 1 FROM mochila_sync_reviews WHERE doc = ? AND state != 'resolved'", (title,)).fetchone() is not None
        finally:
            db.close()

    def open_review(self, title: str):
        db = self.db()
        try:
            db.execute("INSERT INTO mochila_sync_reviews VALUES (?, ?, 'ready')", (self.world.new_id(), title))
            db.commit()
        finally:
            db.close()
        self.diag.append("sync review opened")

    def resolve_review(self, title: str):
        db = self.db()
        try:
            db.execute("UPDATE mochila_sync_reviews SET state = 'resolved' WHERE doc = ? AND state != 'resolved'", (title,))
            db.commit()
        finally:
            db.close()
        self.diag.append("sync review resolved")

    def diverged(self, title: str, other: "FakeDevice") -> bool:
        """Both sides changed the document since the last round that left them equal (the fake's revision graph)."""
        base = self.base.get((other.pin, title))
        mine, theirs = self.edited.get(title, ""), other.edited.get(title, "")
        return base is not None and mine != base and theirs != base and mine != theirs

    def newer(self, title: str, other: "FakeDevice") -> bool:
        """The fake has no revision graph: the side that edited a document last wins."""
        return self.edited.get(title, "") >= other.edited.get(title, "")

    def _nb(self, db, title):
        row = db.execute("SELECT id FROM notebooks WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
        if not row:
            raise HarnessError(f"no notebook {title}", self.role)
        return row[0]

    def _folder(self, db, title):
        row = db.execute("SELECT id FROM folders WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
        if not row:
            raise HarnessError(f"no folder {title}", self.role)
        return row[0]

    def _libreta(self, db, op):
        if op[0] == "import":  # `libreta import <pdf>`: a notebook titled after the file, the PDF as its background
            path = Path(op[1])
            data = path.read_bytes()
            asset = hashlib.sha256(data).hexdigest()
            self.assets.add(asset)
            nb = self.world.new_id()
            db.execute("INSERT INTO notebooks VALUES (?, ?, NULL, NULL)", (nb, path.stem))
            page = self.world.new_id()
            db.execute("INSERT INTO pages VALUES (?, ?, 'a0', NULL)", (page, nb))
            db.execute("INSERT INTO elements VALUES (?, ?, 'pdf', ?, NULL)",
                       (self.world.new_id(), page, json.dumps({"asset": asset, "bytes": len(data)})))
        elif op[:2] == ["new", "folder"]:
            parent = self._folder(db, op[op.index("--parent") + 1]) if "--parent" in op else None
            db.execute("INSERT INTO folders VALUES (?, ?, NULL, ?)", (self.world.new_id(), op[2], parent))
        elif op[0] == "mv":
            dest = None if "--root" in op else self._folder(db, op[op.index("--folder") + 1])
            if db.execute("SELECT 1 FROM notebooks WHERE title = ? AND deleted_at IS NULL", (op[1],)).fetchone():
                db.execute("UPDATE notebooks SET folder_id = ? WHERE title = ? AND deleted_at IS NULL", (dest, op[1]))
            else:
                db.execute("UPDATE folders SET parent_id = ? WHERE id = ?", (dest, self._folder(db, op[1])))
        elif op[0] == "rm":
            db.execute("UPDATE notebooks SET deleted_at = 1 WHERE id = ?", (self._nb(db, op[1]),))
        elif op[0] == "restore":
            row = db.execute("SELECT id FROM notebooks WHERE title = ? AND deleted_at IS NOT NULL", (op[1],)).fetchone()
            if not row:
                raise HarnessError(f"nothing named {op[1]} in the Papelera", self.role)
            db.execute("UPDATE notebooks SET deleted_at = NULL WHERE id = ?", (row[0],))
        elif op[:2] == ["new", "notebook"]:
            nb = self.world.new_id()
            folder = self._folder(db, op[op.index("--folder") + 1]) if "--folder" in op else None
            db.execute("INSERT INTO notebooks VALUES (?, ?, NULL, ?)", (nb, op[2], folder))
            db.execute("INSERT INTO pages VALUES (?, ?, 'a0', NULL)", (self.world.new_id(), nb))
        elif op[:2] == ["new", "page"]:
            nb = self._nb(db, op[2])
            n = db.execute("SELECT COUNT(*) FROM pages WHERE notebook_id = ?", (nb,)).fetchone()[0]
            db.execute("INSERT INTO pages VALUES (?, ?, ?, NULL)", (self.world.new_id(), nb, f"a{n}"))
        elif op[:2] in (["new", "text"], ["new", "stroke"]):
            nb = self._nb(db, op[2])
            page = db.execute("SELECT id FROM pages WHERE notebook_id = ? ORDER BY sort_key DESC", (nb,)).fetchone()[0]
            kind = op[1]
            data = json.dumps({"markdown": op[3]} if kind == "text" else {"seed": op[-1]})
            db.execute("INSERT INTO elements VALUES (?, ?, ?, ?, ?)",
                       (self.world.new_id(), page, kind, data, b"\x01\x02" if kind == "stroke" else None))
        else:
            raise HarnessError(f"fake libreta CLI: unsupported {op}", self.role)

    def _board(self, db, title):
        row = db.execute("SELECT id FROM boards WHERE title = ? AND deleted = 0", (title,)).fetchone()
        if not row:
            raise HarnessError(f"no board {title}", self.role)
        return row[0]

    def _lienzo(self, db, op):
        actor = op[op.index("--actor") + 1] if "--actor" in op else "user"
        if op[:2] == ["board", "new"]:
            parent = self._board(db, op[op.index("--parent") + 1]) if "--parent" in op else None
            db.execute("INSERT INTO boards (id, title, parent_id) VALUES (?, ?, ?)", (self.world.new_id(), op[2], parent))
        elif op[:2] == ["add", "note"]:
            board = self._board(db, op[2])
            batch = None
            perm = getattr(self, "confirm_boards", set())
            if actor != "user" and op[2] in perm:
                batch = self.world.new_id()
                db.execute("INSERT INTO batches VALUES (?, 'pending')", (batch,))
            db.execute("INSERT INTO items (id, board_id, kind, content, batch) VALUES (?, ?, 'note', ?, ?)",
                       (self.world.new_id(), board, json.dumps({"text": op[3]}), batch))
        elif op[0] == "edit":
            board_title, _, card = op[1].partition("#")
            board = self._board(db, board_title)
            for iid, content in db.execute("SELECT id, content FROM items WHERE board_id = ?", (board,)).fetchall():
                if json.loads(content).get("text", "").startswith(card):
                    db.execute("UPDATE items SET content = ? WHERE id = ?", (json.dumps({"text": op[op.index("--text") + 1]}), iid))
                    break
        elif op[0] == "connect":
            board = self._board(db, op[1].partition("#")[0])
            db.execute("INSERT INTO connections VALUES (?, ?, ?, 0)", (self.world.new_id(), board, op[op.index("--label") + 1]))
        elif op[0] == "mv":
            db.execute("UPDATE boards SET parent_id = ? WHERE title = ?", (self._board(db, op[op.index("--parent") + 1]), op[1]))
        elif op[:2] == ["board", "rm"]:
            self._trash(db, self._board(db, op[2]), op[2])
        elif op[:2] == ["trash", "restore"]:
            title = db.execute("SELECT title FROM boards WHERE id = ? AND deleted = 1", (op[2],)).fetchone()
            if not title:
                raise HarnessError(f"no restorable trash entry {op[2]}", self.role)
            db.execute("UPDATE boards SET deleted = 0 WHERE id = ?", (op[2],))
            db.execute("UPDATE trash SET restored_at = 1 WHERE entity_id = ? AND restored_at IS NULL", (op[2],))
            self.edited[title[0]] = self.world.new_id()  # the restore is a new local revision that syncs back
        elif op[:2] == ["board", "permission"]:
            perm = getattr(self, "confirm_boards", set())
            (perm.add if op[3] == "confirm" else perm.discard)(op[2])
            self.confirm_boards = perm
        elif op[0] == "batches":
            return
        elif op[0] == "accept":
            db.execute("UPDATE batches SET status = 'applied' WHERE id = ?", (op[1],))
        else:
            raise HarnessError(f"fake lienzo CLI: unsupported {op}", self.role)

    def _trash(self, db, board_id: str, title: str):
        db.execute("UPDATE boards SET deleted = 1 WHERE id = ?", (board_id,))
        n = db.execute("SELECT COUNT(*) FROM trash").fetchone()[0]
        db.execute("INSERT INTO trash VALUES (?, 'board', ?, ?, ?, NULL, NULL)", (self.world.new_id(), board_id, title, n))

    def deleted_here(self, title: str) -> bool:
        """The board was deleted on this device (no live row, a trashed one): a removal, not a scope exit."""
        if self.world.app == "libreta":
            return trashed_notebook(self.db_path, title)
        db = self.db()
        try:
            live = db.execute("SELECT 1 FROM boards WHERE title = ? AND deleted = 0", (title,)).fetchone()
            gone = db.execute("SELECT 1 FROM boards WHERE title = ? AND deleted = 1", (title,)).fetchone()
            return self.world.app == "lienzo" and not live and gone is not None
        finally:
            db.close()

    def receive_delete(self, title: str) -> int:
        """A remote deletion: the board goes to «Papelera» (recoverable), it is not dropped."""
        db = self.db()
        try:
            if self.world.app == "libreta":
                db.execute("UPDATE notebooks SET deleted_at = 1 WHERE title = ? AND deleted_at IS NULL", (title,))
                db.commit()
                return 1
            row = db.execute("SELECT id FROM boards WHERE title = ? AND deleted = 0", (title,)).fetchone()
            if row:
                self._trash(db, row[0], title)
                db.commit()
            return 1
        finally:
            db.close()

    def cli_output(self, op: list[str]) -> str:
        if op[0] == "batches":
            db = self.db()
            try:
                return json.dumps([{"id": r[0]} for r in db.execute("SELECT id FROM batches WHERE status = 'pending'")])
            finally:
                db.close()
        self.apply(op)
        return ""

    # -- documents (titles) granted to a peer, with their content (pending batches excluded)
    def export(self, title: str) -> dict | None:
        db = self.db()
        try:
            if self.world.app == "libreta":
                row = db.execute("SELECT id, folder_id FROM notebooks WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
                if not row:
                    f = db.execute("SELECT parent_id FROM folders WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
                    return {"kind": "folder", "parent": _folder_title(db, f[0])} if f else None
                pages = []
                for (pid,) in db.execute("SELECT id FROM pages WHERE notebook_id = ? ORDER BY sort_key", (row[0],)).fetchall():
                    pages.append(sorted(db.execute("SELECT kind, data_json, stroke_blob FROM elements WHERE page_id = ?", (pid,)).fetchall(),
                                        key=repr))
                return {"pages": pages, "parent": _folder_title(db, row[1])}
            row = db.execute("SELECT id, parent_id FROM boards WHERE title = ? AND deleted = 0", (title,)).fetchone()
            if not row:
                return None
            items = sorted(db.execute(
                "SELECT kind, content, color FROM items WHERE board_id = ? AND deleted = 0 AND (batch IS NULL OR batch IN "
                "(SELECT id FROM batches WHERE status = 'applied'))", (row[0],)).fetchall(), key=repr)
            conns = sorted(r[0] for r in db.execute("SELECT label FROM connections WHERE board_id = ? AND deleted = 0", (row[0],)))
            parent = None
            if row[1]:
                parent = db.execute("SELECT title FROM boards WHERE id = ?", (row[1],)).fetchone()[0]
            return {"items": items, "connections": conns, "parent": parent}
        finally:
            db.close()

    def _placed(self, db, parent: str | None, visible: set[str], current: str | None) -> str | None:
        """WIRE «Placement» in the fake: a parent folder inside the shared documents is used; otherwise the received
        parent is redacted and the local placement is kept (a new document lands at the root)."""
        if parent is not None and parent in visible:
            row = db.execute("SELECT id FROM folders WHERE title = ? AND deleted_at IS NULL", (parent,)).fetchone()
            return row[0] if row else current
        return current

    def documents(self, titles: set[str]) -> set[str]:
        """The granted titles plus their children (lienzo board subtrees, libreta folder subtrees), as long as they stay
        inside the selection."""
        if self.world.app == "libreta":
            children = ("SELECT c.title FROM folders c JOIN folders p ON c.parent_id = p.id WHERE p.title = ? AND "
                        "c.deleted_at IS NULL AND p.deleted_at IS NULL UNION ALL SELECT n.title FROM notebooks n JOIN "
                        "folders p ON n.folder_id = p.id WHERE p.title = ? AND n.deleted_at IS NULL AND p.deleted_at IS NULL")
        else:
            children = "SELECT c.title FROM boards c JOIN boards p ON c.parent_id = p.id WHERE p.title = ? AND c.deleted = 0"
        db = self.db()
        try:
            out = set(titles)
            frontier = list(titles)
            while frontier:
                t = frontier.pop()
                for (child,) in db.execute(children, (t,) * children.count("?")):
                    if child not in out:
                        out.add(child)
                        frontier.append(child)
            return out
        finally:
            db.close()

    def import_doc(self, title: str, doc: dict, visible: set[str]) -> int:
        """Replaces the local copy; returns the bytes that would travel (0 when identical)."""
        mine = self.export(title)
        if mine == doc:
            return 0
        db = self.db()
        try:
            if self.world.app == "libreta" and doc.get("kind") == "folder":
                row = db.execute("SELECT id, parent_id FROM folders WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
                parent = self._placed(db, doc["parent"], visible, row[1] if row else None)
                if row:
                    db.execute("UPDATE folders SET parent_id = ? WHERE id = ?", (parent, row[0]))
                else:
                    db.execute("INSERT INTO folders VALUES (?, ?, NULL, ?)", (self.world.new_id(), title, parent))
            elif self.world.app == "libreta":
                row = db.execute("SELECT id, folder_id FROM notebooks WHERE title = ? AND deleted_at IS NULL", (title,)).fetchone()
                if not row:  # a restore revives the trashed copy (the same document)
                    row = db.execute("SELECT id, folder_id FROM notebooks WHERE title = ? AND deleted_at IS NOT NULL",
                                     (title,)).fetchone()
                    if row:
                        db.execute("UPDATE notebooks SET deleted_at = NULL WHERE id = ?", (row[0],))
                nb = row[0] if row else self.world.new_id()
                folder = self._placed(db, doc.get("parent"), visible, row[1] if row else None)
                if not row:
                    db.execute("INSERT INTO notebooks VALUES (?, ?, NULL, ?)", (nb, title, folder))
                else:
                    db.execute("UPDATE notebooks SET folder_id = ? WHERE id = ?", (folder, nb))
                db.execute("DELETE FROM elements WHERE page_id IN (SELECT id FROM pages WHERE notebook_id = ?)", (nb,))
                db.execute("DELETE FROM pages WHERE notebook_id = ?", (nb,))
                for i, elements in enumerate(doc["pages"]):
                    pid = self.world.new_id()
                    db.execute("INSERT INTO pages VALUES (?, ?, ?, NULL)", (pid, nb, f"a{i}"))
                    for k, d, blob in elements:
                        db.execute("INSERT INTO elements VALUES (?, ?, ?, ?, ?)", (self.world.new_id(), pid, k, d, blob))
            else:
                row = db.execute("SELECT id FROM boards WHERE title = ? AND deleted = 0", (title,)).fetchone()
                bid = row[0] if row else self.world.new_id()
                parent_id = None
                if doc["parent"] in visible:
                    p = db.execute("SELECT id FROM boards WHERE title = ? AND deleted = 0", (doc["parent"],)).fetchone()
                    parent_id = p[0] if p else None
                elif doc["parent"] is not None:
                    db.execute("INSERT INTO notices VALUES (?)", (title,))  # detached: «Fuera de la selección»
                if row:
                    db.execute("UPDATE boards SET parent_id = ? WHERE id = ?", (parent_id, bid))
                else:
                    db.execute("INSERT INTO boards (id, title, parent_id) VALUES (?, ?, ?)", (bid, title, parent_id))
                db.execute("DELETE FROM items WHERE board_id = ?", (bid,))
                db.execute("DELETE FROM connections WHERE board_id = ?", (bid,))
                for k, c, col in doc["items"]:
                    db.execute("INSERT INTO items (id, board_id, kind, content, color) VALUES (?, ?, ?, ?, ?)",
                               (self.world.new_id(), bid, k, c, col))
                for label in doc["connections"]:
                    db.execute("INSERT INTO connections VALUES (?, ?, ?, 0)", (self.world.new_id(), bid, label))
            db.commit()
        finally:
            db.close()
        moved = len(json.dumps(doc, default=repr))
        for page in doc.get("pages", []):  # a PDF background travels only to a device that lacks it
            for kind, data, _ in page:
                if kind == "pdf":
                    meta = json.loads(data)
                    if meta["asset"] not in self.assets:
                        self.assets.add(meta["asset"])
                        moved += meta["bytes"]
        return moved


def _detach(self: "FakeDevice", title: str) -> int:
    db = self.db()
    try:
        db.execute("UPDATE boards SET parent_id = NULL WHERE title = ?", (title,))
        db.execute("INSERT INTO notices VALUES (?)", (title,))
        db.commit()
        return 1
    finally:
        db.close()


FakeDevice.detach = _detach


class FakeSide(Side):
    """A simulated device answering the step protocol in-process (no screenshots beyond a placeholder PNG)."""

    def __init__(self, role, app, net, artifacts, label, world: FakeWorld, faults: dict | None = None):
        super().__init__(role, app, net, artifacts, label)
        self.platform = platform_of(role)
        self.world = world
        self.dev = FakeDevice(world, role)
        self.faults = faults or {}
        self.home = world.root / role

    @property
    def edits_on_host(self) -> bool:
        return self.platform != "android"

    config: dict | None = None

    def start(self, config):
        self.config = config

    def cli(self, *args):
        self._log(f"cli {self.app.name} {' '.join(args)}")
        return self.dev.cli_output(list(args))

    def copy_db(self, dest):
        return snapshot_db(self.dev.db_path, dest)

    def diagnostics(self):
        return redact("\n".join(self.dev.diag))

    def _fetch_screenshot(self, name, dest):
        dest.write_bytes(_PNG_1PX)

    def _exchange(self, cmd, timeout):
        step, args = cmd["step"], cmd["args"]
        if self.faults.get(step):
            return {"ok": False, "error": self.faults[step], "screenshot": f"{cmd['seq']}-{step}.png"}
        try:
            out = getattr(self, "_step_" + step)(args, timeout)
            extra = [f"{cmd['seq']}-{step}-selection.png"] if step in ("offer", "accept") else []  # like SyncE2ESession.snap
            return {"ok": True, "out": out or {}, "screenshot": f"{cmd['seq']}-{step}.png", "screenshots": extra}
        except HarnessError as e:
            return {"ok": False, "error": str(e), "screenshot": f"{cmd['seq']}-{step}.png"}

    def _others(self):
        return [d for r, d in self.world.devices.items() if r != self.role]

    def _step_enable(self, a, t):
        self.dev.enabled = True

    def _step_seed(self, a, t):
        for op in a["ops"]:
            self.dev.apply(op)

    def _step_edit(self, a, t):
        for op in a["ops"]:
            self.dev.apply(op)

    def _step_showQR(self, a, t):
        ch = base64.urlsafe_b64encode(hashlib.sha256(self.role.encode()).digest()).decode().rstrip("=")
        # Like the apps: the e2e endpoint hook is what this device advertises, else its LAN address.
        ep = (self.config or {}).get("endpoint") or format_endpoint("192.0.2.20", self.net.listen_port)
        self.dev.shown_qr = f"mochila-sync:1?app={self.app.name}&ep={ep}&fp={self.dev.pin}&ch={ch}&exp=0"
        return {"payload": self.dev.shown_qr}

    def _step_injectQR(self, a, t):
        q = parse_qr(a["payload"])
        target = next((d for d in self._others() if d.pin == q["pin"]), None)
        if target is None:
            self.dev.diag.append("sync pairing result=UNAUTHORIZED")
            raise HarnessError("pairing failed: UNAUTHORIZED (the listener's key does not match the QR pin)")
        if self.platform == "android" or target.role.startswith("android"):
            host, port = q["endpoints"][0]
            expected = endpoint_for(self.net, self.world_net(target.role))
            if expected and (host, port) != expected:
                raise HarnessError(f"unreachable endpoint {format_endpoint(host, port)}")
        # PAIR_HELLO carries the scanner's advertised endpoints; the shower dials them later, so they must be how the
        # shower reaches the scanner (not the scanner's way to the shower).
        mine = (self.config or {}).get("endpoint")
        needed = endpoint_for(self.world_net(target.role), self.net)
        if mine and needed and parse_endpoint(mine) != needed:
            raise HarnessError(f"this device advertises {mine}, which its peer cannot dial back")
        with self.world.cond:
            self.dev.pairing = {"with": target.pin}
            target.pairing = {"with": self.dev.pin}
            self.dev.dialable.add(target.pin)  # the scanner remembers the endpoint it dialed
            self.dev.awaiting.add(target.pin)  # the scanner waits for the QR side's proposal
            self.world.cond.notify_all()

    def world_net(self, role):
        return self.world.nets[role]

    def _step_startCode(self, a, t):
        if self.platform in ("mac", "ipad") and not self.world.code_pairing:
            # SyncController.startPairing(.code) on a host that turns code pairing off.
            raise HarnessError("pairing failed: «Usá el código QR para vincular este dispositivo.»")
        with self.world.cond:
            self.dev.pairing = {"code": True}
            self.world.cond.notify_all()
            other = self._others()[0]
            if not self.world.cond.wait_for(lambda: (other.pairing or {}).get("code") or (other.pairing or {}).get("with"), t):
                raise HarnessError("the other device never started code pairing")
            self.dev.pairing = {"with": other.pin}
            if self.dev.pin < other.pin:
                self.dev.awaiting.add(other.pin)  # the lower pin dials, so it waits for the other side's proposal
            self.world.cond.notify_all()
            pins = sorted([self.dev.pin, other.pin])
            return {"code": f"{int(hashlib.sha256(''.join(pins).encode()).hexdigest()[:8], 16) % 10**6:06d}"}

    def _step_confirm(self, a, t):
        with self.world.cond:
            if not self.world.cond.wait_for(lambda: self.dev.pairing and "with" in self.dev.pairing, t):
                raise HarnessError("pairing did not reach the confirmation")
            peer_pin = self.dev.pairing["with"]
            self.dev.peers[peer_pin] = "paired"
            # Like SyncController: the Debug peer hint is remembered for the new peer. Without it, a peer behind the
            # emulator NAT (no discovery) can only be reached by the side that scanned its QR.
            peer = next(d for d in self._others() if d.pin == peer_pin)
            needed = endpoint_for(self.net, self.world_net(peer.role))
            hint = (self.config or {}).get("peerEndpoint")
            if needed is None or (hint and parse_endpoint(hint) == needed):
                self.dev.dialable.add(peer_pin)
            self.world.cond.notify_all()
            return {}

    def _step_peers(self, a, t):
        return {"pins": sorted(self.dev.peers)}

    def _step_awaiting(self, a, t):
        return {"waiting": a["peer"] in self.dev.awaiting}

    def _peer(self, pin) -> FakeDevice:
        if pin not in self.dev.peers:
            raise HarnessError(f"unknown peer {pin[:8]}")
        return next(d for d in self._others() if d.pin == pin)

    def _capacity(self, peer: FakeDevice, need: int = 2) -> tuple[list[dict], int]:
        free = int((self.config or {}).get("freeMB") or 51200)
        return [{"text": f"{n} · A descargar {need - 1} MB · Necesita {need} MB · Libres {free} MB", "ready": free >= need}
                for n in (self.role, peer.role)], free

    def _need_mb(self, title: str) -> int:
        """2 MB, plus twice a PDF background's size (download and temporary copy), as the estimator counts it."""
        if self.world.app != "libreta":
            return 2
        db = self.dev.db()
        try:
            rows = db.execute("SELECT e.data_json FROM elements e JOIN pages p ON e.page_id = p.id JOIN notebooks n "
                              "ON p.notebook_id = n.id WHERE n.title = ? AND e.kind = 'pdf'", (title,)).fetchall()
        finally:
            db.close()
        return 2 + sum(2 * -(-json.loads(r[0])["bytes"] // 1_000_000) for r in rows)

    def _step_offer(self, a, t):
        peer = self._peer(a["peer"])
        self.dev.awaiting.discard(a["peer"])  # «Elegir desde este dispositivo» on the waiting side
        self.dev.grants.setdefault(a["peer"], set()).add(a["title"])
        capacity, free = self._capacity(peer, self._need_mb(a["title"]))
        if free < self._need_mb(a["title"]):
            self.dev.grants[a["peer"]].discard(a["title"])  # «Sin espacio»: nothing is approved, the draft is cancelled
            out = {"capacity": capacity, "blocked": True}
            if a.get("reduce"):  # unticked again: what is left fits
                reduced, _ = self._capacity(peer)
                out["reduced"] = {"capacity": reduced, "blocked": free < 2}
            return out
        return {"capacity": capacity}

    def _step_pause(self, a, t):
        self._peer(a["peer"])
        self.dev.paused = bool(a.get("paused", True))
        return {"paused": self.dev.paused}

    def _step_accept(self, a, t):
        peer = self._peer(a["peer"])
        capacity, free = self._capacity(peer)
        if free < 2 or self.world.accept_blocked:
            return {"capacity": capacity, "blocked": True}  # «Sin espacio» on the approving side: nothing approved
        with self.world.cond:
            self.dev.approved[a["peer"]] = True
            peer.approved[self.dev.pin] = True
            self._round(peer)
        return {"capacity": capacity}

    def _round(self, peer: FakeDevice) -> int:
        if peer.pin not in self.dev.dialable:
            self.dev.diag.append("sync round dir=out outcome=failure")
            raise HarnessError("the paired device is unreachable (no discovery across the emulator NAT and no peer endpoint)")
        moved = 0
        for src, dst in ((self.dev, peer), (peer, self.dev)):
            if not (src.approved.get(dst.pin) and dst.approved.get(src.pin)):
                continue
            offered = src.grants.get(dst.pin, set()) | dst.grants.get(src.pin, set())
            if not offered:
                continue
            docs = src.documents(offered)
            exported = {t: src.export(t) for t in docs}

            def depth(t: str) -> int:
                parent = (exported.get(t) or {}).get("parent")
                return depth(parent) + 1 if parent in exported else 0

            for title in sorted(docs, key=lambda t: (depth(t), t)):  # parents before children
                doc = exported[title]
                if (self.world.closes_remote_reviews and dst.reviewing(title) and not src.reviewing(title)
                        and src.base.get((dst.pin, title)) == dst.edited.get(title)):
                    dst.resolve_review(title)  # the decision descends from both heads: the peer's review closes
                if src.reviewing(title) or dst.reviewing(title):
                    continue  # neither head moves until a choice is made
                if self.world.opens_reviews and src.diverged(title, dst):
                    src.open_review(title)
                    dst.open_review(title)
                    continue
                if doc is not None and src.newer(title, dst):
                    moved += dst.import_doc(title, doc, docs)
                    dst.edited[title] = src.edited.get(title, "")
                if src.edited.get(title) == dst.edited.get(title):
                    src.base[(dst.pin, title)] = dst.base[(src.pin, title)] = src.edited.get(title, "")
            for title in sorted(src.sent.get(dst.pin, set()) - docs):
                if src.deleted_here(title):
                    moved += dst.receive_delete(title)  # deletion: into the receiver's «Papelera»
                else:
                    moved += dst.detach(title)  # scope exit: the receiver keeps it, detached, with a notice
            src.sent[dst.pin] = docs
        line = f"sync session end=done sent=1 received=1 bytesIn={moved} bytesOut=0"
        self.dev.diag.append(line)
        peer.diag.append(line)
        return moved

    def _step_syncNow(self, a, t):
        peer = self._peer(a["peer"])
        shared = self.dev.grants.get(peer.pin) or peer.grants.get(self.dev.pin)
        if not shared and self.world.revoked_hides_sync_now:
            if a.get("optional"):
                return {"skipped": True}  # like the Apple status screen: «Sin acceso a documentos», no button
            raise HarnessError("sync.status.syncNow did not appear in 15 s")
        with self.world.cond:
            self._round(peer)

    def _step_waitUpToDate(self, a, t):
        self._peer(a["peer"])
        return {"title": "Al día"}

    def _step_revoke(self, a, t):
        peer = self._peer(a["peer"])
        self.dev.grants.pop(peer.pin, None)
        peer.grants.pop(self.dev.pin, None)
        self.dev.approved.pop(peer.pin, None)

    def _step_screenshot(self, a, t):
        if not a.get("title") or self.platform == "android":  # like SyncE2EDriver: Android does not read notices
            return {}
        db = self.dev.db()
        try:
            return {"notice": db.execute("SELECT 1 FROM notices WHERE doc = ?", (a["title"],)).fetchone() is not None}
        finally:
            db.close()

    def _step_relaunch(self, a, t):
        return {}  # every platform restarts (Android: AdbSide._relaunch, from the orchestrator)

    def _step_reviews(self, a, t):
        db = self.dev.db()
        try:
            rows = db.execute("SELECT doc FROM mochila_sync_reviews WHERE state != 'resolved'").fetchall()
        finally:
            db.close()
        return {"titles": [f"Revisar versiones · {r[0]}" for r in rows]}

    def _step_resolve(self, a, t):
        peer = self._peer(a["peer"])
        title = a["title"]
        if not self.dev.reviewing(title):
            raise HarnessError(f"no «Revisar versiones» row names «{title}»")
        with self.world.cond:
            if a["choice"] == "theirs":
                self.dev.import_doc(title, peer.export(title), {title})
            elif a["choice"] != "mine":
                raise HarnessError(f"the fake resolves mine or theirs, not {a['choice']}")
            self.dev.resolve_review(title)
            # A new revision whose parents are both heads: the peer's head is now its ancestor.
            self.dev.edited[title] = self.world.new_id()
            self.dev.base[(peer.pin, title)] = peer.edited.get(title, "")
        return {"resolved": True}

    def _step_quit(self, a, t):
        return {}


_PNG_1PX = (b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89"
            + b"\x00\x00\x00\rIDATx\x9cc\xf8\xff\xff?\x00\x05\xfe\x02\xfe\xa7\x35\x81\x84"
            + b"\x00\x00\x00\x00IEND\xaeB`\x82")


# ---------------------------------------------------------------------------------------------------------------------
# Devices (real driver): preflight, builds, boot


@dataclasses.dataclass
class Tools:
    adb: str
    emulator: str
    sdk: Path


def find_tools() -> Tools:
    sdk = Path(os.environ.get("ANDROID_HOME") or Path.home() / "Library/Android/sdk")
    return Tools(str(sdk / "platform-tools/adb"), str(sdk / "emulator/emulator"), sdk)


NE_PREFERENCES = Path("/Library/Preferences/com.apple.networkextension.plist")


def local_network_status(bundle: str, path: Path = NE_PREFERENCES) -> str:
    """macOS Local Network privacy for `bundle`: allowed, denied, undetermined (the system prompt is still to come, and
    nobody answers it in an unattended run) or unknown (the store cannot be read). The decisions live in the
    NetworkExtension preferences (an NSKeyedArchiver plist readable by everyone): one rule per SigningIdentifier, with
    MulticastPreferenceSet once the user answered and DenyMulticast when the answer was «No permitir»."""
    import plistlib
    try:
        with path.open("rb") as f:
            objects = plistlib.load(f).get("$objects", [])
    except (OSError, ValueError, plistlib.InvalidFileException, AttributeError):
        return "unknown"

    def deref(v):
        return objects[v.data] if isinstance(v, plistlib.UID) and v.data < len(objects) else v

    answers = [bool(o.get("DenyMulticast")) for o in objects
               if isinstance(o, dict) and deref(o.get("SigningIdentifier")) == bundle and o.get("MulticastPreferenceSet")]
    if not answers:
        return "undetermined"
    return "denied" if any(answers) else "allowed"


def local_network_blocker(app: AppSpec, status: str) -> str | None:
    if status in ("allowed", "unknown"):
        return None
    what = "was denied" if status == "denied" else "was never granted (the system prompt would wait for a click)"
    return (f"Local Network access for the Debug {app.title} app ({app.mac_bundle}) {what}: grant it once in System "
            f"Settings → Privacy & Security → Local Network ({app.title} on), or run the Debug app, turn sync on and "
            f"answer «Permitir»; then rerun (`make -C sync e2e-local-network OPEN=1` shows both apps and opens that pane; "
            f"--no-local-network-check skips this check)")


LOCAL_NETWORK_PANE = "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork"


def cmd_local_network(args, path: Path = NE_PREFERENCES, opener: Callable[[str], object] | None = None) -> int:
    """The one-time manual step of the mac-* pairs: the Local Network decision of each Debug macOS app (README «One-time
    setup on the Mac»). Exits 0 when every app is allowed; `--open` opens System Settings at Privacy & Security → Local
    Network, the only place a denied decision can be changed (macOS never asks again)."""
    missing = []
    for app in APPS.values():
        status = local_network_status(app.mac_bundle, path)
        print(f"  {app.title:8} {app.mac_bundle:22} {status}")
        if status != "allowed":
            missing.append(app.title)
    if not missing:
        return 0
    print(f"Turn on {' and '.join(missing)} in System Settings → Privacy & Security → Local Network "
          "(never-asked apps appear there once the Debug app has run and turned sync on).")
    if args.open:
        (opener or (lambda url: subprocess.run(["open", url], check=False)))(LOCAL_NETWORK_PANE)
    return 1


def devtools_blocker(r: subprocess.CompletedProcess) -> str | None:
    """«Developer mode is currently enabled.» passes and «… disabled» blocks. A status that cannot be read («Failed to
    get right definition» from some shells) used to block every Apple pair as «disabled»: it only warns now."""
    text = (r.stdout or "") + (r.stderr or "")
    if "currently enabled" in text:
        return None
    if "currently disabled" in text:
        return "developer tools access is disabled (sudo DevToolsSecurity -enable)"
    # Unreadable is not «disabled»: warn and go on (xcodebuild then fails with its own reason if access is really off).
    print(f"warning: developer tools access could not be read (DevToolsSecurity -status: "
          f"{text.strip()[:160] or r.returncode}); continuing")
    return None


def preflight(app: AppSpec, roles: set[str], tools: Tools, local_network: bool = True) -> dict[str, str]:
    """Why each platform cannot run here (empty when everything is available)."""
    blocked = {}
    platforms = {platform_of(r) for r in roles}
    if platforms & {"mac", "ipad"}:
        if not shutil.which("xcodebuild"):
            blocked["mac"] = blocked["ipad"] = "xcodebuild is not installed"
        else:
            why = devtools_blocker(subprocess.run(["DevToolsSecurity", "-status"], capture_output=True, text=True))
            if why:
                blocked["mac"] = blocked["ipad"] = why
    if "mac" in platforms and "mac" not in blocked and local_network:
        # The macOS app is not sandbox-exempt from Local Network privacy (Darwin 25 prompts on first use); the
        # simulators do not enforce it.
        why = local_network_blocker(app, local_network_status(app.mac_bundle))
        if why:
            blocked["mac"] = why
    if "ipad" in platforms and "ipad" not in blocked:
        r = subprocess.run(["xcrun", "simctl", "list", "devices", "available"], capture_output=True, text=True)
        want = app.ipad_sims[:2 if "ipad2" in roles else 1]
        missing = [n for n in want if f"    {n} (" not in r.stdout]
        if missing:
            blocked["ipad"] = f"no available simulator named {', '.join(missing)}"
    if "android" in platforms:
        if not Path(tools.adb).exists() or not Path(tools.emulator).exists():
            blocked["android"] = f"the Android SDK is not at {tools.sdk}"
        else:
            r = subprocess.run([tools.emulator, "-list-avds"], capture_output=True, text=True)
            if app.avd not in r.stdout.split():
                blocked["android"] = f"the AVD {app.avd} does not exist"
    return blocked


def disk_blocker(path: Path, min_gb: float) -> str | None:
    """Why a run must not start for lack of disk: device logs, xcresults and DB copies run to gigabytes, and a full data
    volume wedges the emulators and simulators mid-run."""
    probe = path
    while not probe.exists() and probe != probe.parent:
        probe = probe.parent
    free = shutil.disk_usage(probe).free / 2**30
    if free < min_gb:
        return (f"only {free:.1f} GB free on the volume of {path} (the harness needs {min_gb:g} GB; "
                f"remove old runs with make -C sync e2e-clean KEEP=n)")
    return None


def prune_runs(root: Path, keep: int, current: Path | None = None) -> list[Path]:
    """Removes all but the newest `keep` run directories of `root` (never `current`); keep <= 0 removes them all."""
    runs = sorted(p for p in root.glob("*") if p.is_dir() and p != current) if root.exists() else []
    if current is not None:
        keep -= 1  # the current run counts as one of the kept
    removed = runs[:max(0, len(runs) - max(keep, 0))]
    for run in removed:
        shutil.rmtree(run, ignore_errors=True)
    return removed


def _raise_interrupt(signum, frame):
    raise KeyboardInterrupt


def emulator_mode(instances: int) -> str:
    """The emulator refuses a second instance of an AVD unless every instance runs `-read-only`."""
    return "read-only" if instances > 1 else "writable"


def run_driver(script: str, *args: str, log: Path | None = None, timeout: float = 3600) -> None:
    cmd = [str(E2E_DIR / script), *args]
    out = log.open("a") if log else subprocess.DEVNULL
    try:
        r = subprocess.run(cmd, stdout=out, stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired:
        # A hung boot or build blocks only its platform (_prepare_platform catches HarnessError), never the run.
        raise HarnessError(f"{script} {' '.join(args[:2])} timed out after {timeout:g}s"
                           + (f" (see {log})" if log else "")) from None
    finally:
        if log:
            out.close()
    if r.returncode != 0:
        raise HarnessError(f"{script} {' '.join(args[:2])} failed with {r.returncode}" + (f" (see {log})" if log else ""))


# ---------------------------------------------------------------------------------------------------------------------
# Runner


class Runner:
    def __init__(self, args: argparse.Namespace):
        self.args = args
        self.app = APPS[args.app]
        stamp = _dt.datetime.now().strftime("%Y%m%d-%H%M%S")
        self.run_id = stamp
        self.root = Path(args.artifacts) / stamp / self.app.name
        self.report = Report(self.root, self.app.name)
        self.tools = find_tools()
        self.locks: list[DirLock] = []
        self.booted: list[str] = []
        self.background: list[subprocess.Popen] = []
        self.world: FakeWorld | None = None

    def pairs(self) -> list[str]:
        names = [p.strip() for p in self.args.pairs.split(",") if p.strip()]
        for p in names:
            if p not in PAIRS and p not in CHAINS:
                raise SystemExit(f"unknown pair {p!r} (known: {', '.join([*PAIRS, *CHAINS])})")
        return names

    def run(self) -> int:
        pairs = self.pairs()
        self.root.mkdir(parents=True, exist_ok=True)
        roles = {r for p in pairs for r in roles_of(p)}
        blocked = {} if self.args.driver == "fake" else preflight(
            self.app, roles, self.tools, not getattr(self.args, "no_local_network_check", False))
        if self.args.driver == "real":
            # Retention: older runs go first, then the free space check (a full volume wedges the devices mid-run).
            keep = getattr(self.args, "keep_runs", DEFAULT_KEEP_RUNS)
            for old in prune_runs(Path(self.args.artifacts), keep, self.root.parent) if keep > 0 else []:
                print(f"removed old e2e run {old.name}")
            why = disk_blocker(self.root, getattr(self.args, "min_free_gb", MIN_FREE_GB))
            if why:
                blocked.update({platform_of(r): why for r in roles})
        # SIGTERM unwinds like Ctrl-C: the pair's sides are killed (process groups), exchange directories removed,
        # emulators shut down and the locks released before exiting.
        previous = signal.signal(signal.SIGTERM, _raise_interrupt) if threading.current_thread() is threading.main_thread() else None
        interrupted = finished = False
        try:
            self.report.write(complete=False)
            if self.args.driver == "real":
                self._prepare(roles, blocked)
            for p in pairs:
                why = next((blocked[platform_of(r)] for r in roles_of(p) if platform_of(r) in blocked), None)
                for d in (["abc"] if p in CHAINS else self.args.directions.split(",")):
                    if why:
                        self.report.add(Check(f"{p}/{d}", "blocked", why))
                        continue
                    try:
                        self.run_pair(p, d)
                    finally:
                        self.report.write(complete=False)
            finished = True
        except KeyboardInterrupt:
            interrupted = True
            self.report.add(Check("run", "fail", "interrupted (SIGINT or SIGTERM)"))
        except Exception as e:  # a harness bug: record it, keep the partial summary, then let it surface
            self.report.add(Check("run", "fail", f"aborted: {type(e).__name__}: {e}"))
            raise
        finally:
            self._teardown()
            text = self.report.write(complete=finished)
            if previous is not None:
                signal.signal(signal.SIGTERM, previous)
        print("\n" + text)
        print(f"\nArtifacts: {self.root}")
        if interrupted:
            return 130
        counts = self.report.counts()
        if counts["blocked"] and not (counts["pass"] or counts["fail"]):
            print("\nNothing ran: every check is blocked (see the reasons above).")
            return 1
        return 0 if self.report.ok and not (self.args.strict and counts["blocked"]) else 1

    # -- real devices
    def _prepare(self, roles: set[str], blocked: dict[str, str]):
        log = self.root / "prepare.log"
        platforms = {platform_of(r) for r in roles} - set(blocked)
        if platforms & {"mac", "ipad"}:
            lock = DirLock(GUI_LOCK, owner=False, wait=self.args.lock_wait, write_owner=True)
            print(f"Waiting for the GUI lock {GUI_LOCK}…", flush=True)
            if not lock.acquire():
                for p in ("mac", "ipad"):
                    blocked[p] = f"the GUI lock {GUI_LOCK} is held by another run"
            else:
                self.locks.append(lock)
        if "android" in platforms:
            lock = DirLock(self.app.android_lock, owner=True, wait=self.args.lock_wait)
            print(f"Waiting for the emulator lock {self.app.android_lock}…", flush=True)
            if not lock.acquire():
                blocked["android"] = f"the emulator lock {self.app.android_lock} is held by another run"
            else:
                self.locks.append(lock)
        if self.args.skip_build:
            print("Skipping builds (--skip-build)", flush=True)
        else:
            # Mac and simulator seeds and edits go through the host CLI: without it those sides cannot run (Android
            # sides only lose the CLI export checks, which are then skipped).
            try:
                run_driver("build.sh", self.app.name, "cli", log=log)
            except HarnessError as e:
                for p in {"mac", "ipad"} & platforms:
                    blocked.setdefault(p, f"preparation failed: {e}")
        # One try per platform: a failure blocks that platform only, the others still run.
        for p in ("mac", "ipad", "android"):
            if p in platforms:
                self._prepare_platform({p}, blocked, lambda p=p: self._prepare_one(p, roles, log))

    def _prepare_platform(self, platforms: set[str], blocked: dict[str, str], step: Callable[[], None]):
        if not platforms or platforms <= set(blocked):
            return
        try:
            step()
        except HarnessError as e:
            for p in platforms:
                blocked.setdefault(p, f"preparation failed: {e}")

    def _prepare_one(self, p: str, roles: set[str], log: Path):
        if not self.args.skip_build:
            print(f"Building {self.app.name} for {p}…", flush=True)
            run_driver("build.sh", self.app.name, p, log=log)
        if p == "ipad":
            n = 2 if "ipad2" in roles else 1
            for name in self.app.ipad_sims[:n]:
                run_driver("ios_sim.sh", "boot", self.app.name, name, log=log, timeout=IOS_BOOT_TIMEOUT)
        elif p == "android":
            ports = self.app.emu_ports[:2 if "android2" in roles else 1]
            for port in ports:
                run_driver("android_emu.sh", "boot", self.app.name, self.app.avd, str(port), emulator_mode(len(ports)),
                           log=log, timeout=600)
                self.booted.append(f"emulator-{port}")
                run_driver("android_emu.sh", "install", self.app.name, f"emulator-{port}", log=log, timeout=600)
                self.background.append(subprocess.Popen(
                    [self.tools.adb, "-s", f"emulator-{port}", "logcat", "-v", "threadtime"],
                    stdout=(self.root / f"logcat-emulator-{port}.txt").open("w"), stderr=subprocess.STDOUT,
                    start_new_session=True))

    def _teardown(self):
        for proc in self.background:
            proc.terminate()
        for serial in self.booted:
            subprocess.run([str(E2E_DIR / "android_emu.sh"), "kill", self.app.name, serial], capture_output=True)
        for lock in reversed(self.locks):
            lock.release()

    def make_side(self, role: str, net: SideNet, artifacts: Path, label: str) -> Side:
        if self.args.driver == "fake":
            faults = {}
            if self.args.fail_step and self.args.fail_step.split("@")[1:] in ([], [label[0]]):
                faults[self.args.fail_step.split("@")[0]] = "injected failure (--fail-step)"
            return FakeSide(role, self.app, net, artifacts, label, self.world, faults)
        plat = platform_of(role)
        if plat == "android":
            return AdbSide(role, self.app, net, artifacts, label, self.tools.adb, [str(E2E_DIR / "android_emu.sh")])
        if plat == "mac":
            return ExchangeSide(role, self.app, net, artifacts, label, [str(E2E_DIR / "macos.sh")], self.run_id)
        sim = self.app.ipad_sims[1 if role == "ipad2" else 0]
        return ExchangeSide(role, self.app, net, artifacts, label, [str(E2E_DIR / "ios_sim.sh"), "--sim", sim], self.run_id)

    def run_pair(self, pair_name: str, direction: str):
        if pair_name in CHAINS:
            return self.run_chain(pair_name)
        first, second = PAIRS[pair_name]
        a_role, b_role = (first, second) if direction == "ab" else (second, first)
        artifacts = self.root / pair_name / direction
        artifacts.mkdir(parents=True, exist_ok=True)
        serials = {r: f"emulator-{self.app.emu_ports[1 if r == 'android2' else 0]}" for r in (first, second)}
        nets = assign_network((first, second), self.args.base_port, serials)
        if self.args.driver == "fake":
            self.world = FakeWorld(self.app.name, Path(tempfile.mkdtemp(prefix="mochila-e2e-fake-")))
            self.world.nets = nets
        a = self.make_side(a_role, nets[a_role], artifacts, f"A={a_role}")
        b = self.make_side(b_role, nets[b_role], artifacts, f"B={b_role}")
        ctx = Ctx(self.app, pair_name, direction, a, b, nets, self.report, artifacts, self.args.inject, self.args.step_timeout,
                  pairing=getattr(self.args, "pairing", "qr"), free_mb=self.args.free_mb,
                  pause_wait=0 if self.args.driver == "fake" else getattr(self.args, "pause_wait", 15),
                  big_pdf_mb=self.args.big_pdf_mb if self.args.big_pdf_mb is not None else (1 if self.args.driver == "fake" else 20))
        print(f"\n== {self.app.name} {pair_name} {direction}: A={a_role} B={b_role}", flush=True)
        started = []
        interrupted = False
        try:
            for side, other in ((a, b), (b, a)):
                env = {"MOCHILA_SYNC_E2E": "1", "app": self.app.name, "role": side.role, "run": self.run_id}
                if needs_fixed_ports((first, second)):
                    env["port"] = side.net.listen_port
                    ep = advertised_endpoint(side.net, other.net)
                    if ep:
                        env["endpoint"] = format_endpoint(*ep)
                    dial = endpoint_for(side.net, other.net)
                    if dial:  # discovery cannot see an emulator: where the paired device listens
                        env["peerEndpoint"] = format_endpoint(*dial)
                if self.args.free_mb:
                    env["freeMB"] = self.args.free_mb
                if platform_of(side.role) == "mac":  # the peer's screens and logs show this, never the real computer name
                    env["deviceName"] = E2E_MAC_NAME
                started.append(side)  # before start: an interrupt during start still kills its driver
                side.start(env)
            scenario(ctx)
            if ctx.inject == "wrong-pin":
                self.report.add(Check(f"{ctx.name} wrong pin is refused", "fail", "pairing succeeded with a wrong pin", b.label, "confirm"))
            elif ctx.soft_failures:
                first = ctx.soft_failures[0]
                self.report.add(Check(f"{ctx.name} scenario", "fail", f"{len(ctx.soft_failures)} check(s) failed; first: {first}",
                                      first.device, first.step))
                self._failure_file(artifacts, first)
            else:
                self.report.add(Check(f"{ctx.name} scenario", "pass"))
        except HarnessError as e:
            if ctx.inject == "wrong-pin" and e.step in ("injectQR", "confirm", "peers"):
                self.report.add(Check(f"{ctx.name} wrong pin is refused", "pass", str(e), e.device, e.step))
                self._failure_file(artifacts, e, expected=True)
            else:
                if not any(c.status == "fail" and c.name.startswith(ctx.name) for c in self.report.checks):
                    self.report.add(Check(f"{ctx.name} scenario", "fail", str(e), e.device, e.step))
                self._failure_file(artifacts, e)
        except KeyboardInterrupt:
            interrupted = True
            raise
        finally:
            for side in started:
                try:
                    side.kill() if interrupted else side.stop()
                except Exception as e:  # keep tearing down the other side
                    print(f"stop {side.label}: {e}", flush=True)
            for side in (a, b):
                side.timeline.close()
                if isinstance(side, ExchangeSide) and not self.args.keep_devices:
                    side.remove()

    def run_chain(self, name: str):
        """Three sides (A, B, C), two pairs (A–B, B–C) and chain_scenario; Bonjour sides only (CHAINS)."""
        roles = CHAINS[name]
        artifacts = self.root / name / "abc"
        artifacts.mkdir(parents=True, exist_ok=True)
        nets = assign_network(roles, self.args.base_port)
        if self.args.driver == "fake":
            self.world = FakeWorld(self.app.name, Path(tempfile.mkdtemp(prefix="mochila-e2e-fake-")))
            self.world.nets = nets
        sides = [self.make_side(r, nets[r], artifacts, f"{x}={r}") for x, r in zip("ABC", roles)]
        a, b, c = sides
        common = dict(pairing="qr", free_mb=self.args.free_mb, pause_wait=0, big_pdf_mb=0)
        ab = Ctx(self.app, name, "ab", a, b, nets, self.report, artifacts, None, self.args.step_timeout, **common)
        bc = Ctx(self.app, name, "bc", b, c, nets, self.report, artifacts, None, self.args.step_timeout, **common)
        print(f"\n== {self.app.name} {name}: A={roles[0]} B={roles[1]} C={roles[2]}", flush=True)
        started = []
        interrupted = False
        try:
            for side in sides:
                env = {"MOCHILA_SYNC_E2E": "1", "app": self.app.name, "role": side.role, "run": self.run_id}
                if self.args.free_mb:
                    env["freeMB"] = self.args.free_mb
                if platform_of(side.role) == "mac":
                    env["deviceName"] = E2E_MAC_NAME
                started.append(side)
                side.start(env)
            chain_scenario(ab, bc)
            soft = ab.soft_failures + bc.soft_failures
            if soft:
                self.report.add(Check(f"{name}/abc scenario", "fail", f"{len(soft)} check(s) failed; first: {soft[0]}",
                                      soft[0].device, soft[0].step))
                self._failure_file(artifacts, soft[0])
            else:
                self.report.add(Check(f"{name}/abc scenario", "pass"))
        except HarnessError as e:
            if not any(c.status == "fail" and c.name.startswith(name) for c in self.report.checks):
                self.report.add(Check(f"{name}/abc scenario", "fail", str(e), e.device, e.step))
            self._failure_file(artifacts, e)
        except KeyboardInterrupt:
            interrupted = True
            raise
        finally:
            for side in started:
                try:
                    side.kill() if interrupted else side.stop()
                except Exception as e:
                    print(f"stop {side.label}: {e}", flush=True)
            for side in sides:
                side.timeline.close()
                if isinstance(side, ExchangeSide) and not self.args.keep_devices:
                    side.remove()

    def _failure_file(self, artifacts: Path, e: HarnessError, expected: bool = False):
        shots = sorted((artifacts / "steps").glob("*.png"))
        lines = [("EXPECTED FAILURE" if expected else "FAILURE") + f": step {e.step or '?'} on {e.device or '?'}",
                 f"reason: {redact(str(e))}",
                 f"timeline: {artifacts / 'steps.log'}",
                 f"last screenshots: {', '.join(p.name for p in shots[-4:]) or 'none'}",
                 f"device logs: {artifacts / 'devices'}",
                 f"diagnostics (redacted): {artifacts / 'diagnostics'}"]
        (artifacts / "failure.txt").write_text("\n".join(lines) + "\n")
        print("\n".join("   " + line for line in lines), flush=True)


def cmd_list(args) -> int:
    print("Pairs (both directions: ab, ba):")
    for name, (x, y) in PAIRS.items():
        print(f"  {name:16} {x} <-> {y}")
    print("Chains (opt-in, --pairs <name>; A <-> B <-> C, A and C never pair):")
    for name, (x, y, z) in CHAINS.items():
        print(f"  {name:22} {x} <-> {y} <-> {z}")
    print("\nApps: " + ", ".join(APPS))
    root = Path(args.artifacts)
    runs = sorted(p for p in root.glob("*") if p.is_dir()) if root.exists() else []
    print(f"\nRuns in {root}:" + ("" if runs else " none"))
    for run in runs[-20:]:
        for summary in sorted(run.glob("*/summary.json")):
            data = json.loads(summary.read_text())
            counts = data.get("counts", {})
            print(f"  {run.name} {summary.parent.name:8} " + " ".join(f"{k}={v}" for k, v in counts.items())
                  + ("" if data.get("complete", True) else " (partial)"))
    return 0


def cmd_clean(args) -> int:
    for run in prune_runs(Path(args.artifacts), args.keep):
        print(f"removed {run}")
    for stale in EXCHANGE_ROOT.glob("mochila-e2e-*"):  # exchange directories left by interrupted runs (a day old)
        if time.time() - stale.stat().st_mtime > 86400:
            shutil.rmtree(stale, ignore_errors=True)
    return 0


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--artifacts", default=str(DEFAULT_ARTIFACTS))
    sub = ap.add_subparsers(dest="cmd", required=True)
    run = sub.add_parser("run")
    run.add_argument("--app", choices=sorted(APPS), required=True)
    run.add_argument("--pairs", default=",".join(PAIRS))
    run.add_argument("--directions", default="ab,ba")
    run.add_argument("--driver", choices=("real", "fake"), default="real")
    run.add_argument("--inject", choices=("wrong-pin",), help="deliberate failure: the scanner gets a QR with another pin")
    run.add_argument("--pairing", choices=("qr", "code"), default="qr",
                     help="code: SAS code pairing between Bonjour sides (enabled in the apps since 2026-12-17)")
    run.add_argument("--fail-step", help="fake driver: make STEP fail (STEP@A or STEP@B for one side)")
    run.add_argument("--base-port", type=int, default=47310)
    run.add_argument("--free-mb", help="Debug override of the free space both sides report (MOCHILA_SYNC_FREE_MB)")
    run.add_argument("--step-timeout", type=float, default=180)
    run.add_argument("--pause-wait", type=float, default=15, help="seconds to watch for traffic while A is paused")
    run.add_argument("--big-pdf-mb", type=int, default=None,
                     help="Libreta: size of the generated PDF for the one-stroke check (default 20; fake driver 1; 0 skips)")
    run.add_argument("--lock-wait", type=float, default=5400)
    run.add_argument("--keep-runs", type=int, default=DEFAULT_KEEP_RUNS,
                     help="real driver: keep only the newest N runs in the artifacts directory, this one included (0 keeps all)")
    run.add_argument("--min-free-gb", type=float, default=MIN_FREE_GB,
                     help="real driver: block the run when the artifacts volume has less free space")
    run.add_argument("--skip-build", action="store_true")
    run.add_argument("--keep-devices", action="store_true", help="keep exchange directories (and libraries) afterwards")
    run.add_argument("--no-local-network-check", action="store_true",
                     help="skip the macOS Local Network authorization preflight of the Debug app")
    run.add_argument("--strict", action="store_true", help="blocked checks fail the run too")
    ls = sub.add_parser("list")
    ls.set_defaults()
    clean = sub.add_parser("clean")
    clean.add_argument("--keep", type=int, default=0)
    ln = sub.add_parser("local-network", help="Local Network decision of the Debug macOS apps (mac-* pairs)")
    ln.add_argument("--open", action="store_true", help="open System Settings at Privacy & Security → Local Network")
    args = ap.parse_args(argv)
    if args.cmd == "local-network":
        return cmd_local_network(args)
    if args.cmd == "list":
        return cmd_list(args)
    if args.cmd == "clean":
        return cmd_clean(args)
    register_names(*host_names())
    return Runner(args).run()


if __name__ == "__main__":
    sys.exit(main())
