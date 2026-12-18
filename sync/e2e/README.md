# Same-network simulator harness (M18 Libreta, M24 Lienzo)

`make -C sync e2e APP=libreta|lienzo PAIRS=…` runs real Debug builds of the apps on this Mac with throwaway libraries
and syncs them pair by pair, in both directions:

| Pair | Sides | Network |
| --- | --- | --- |
| `mac-ipad` | macOS app ↔ iPad simulator | real Bonjour; QR pairing with an injected payload |
| `ipad-ipad` | iPad Pro 11-inch (M5) ↔ iPad Air 11-inch (M3) | real Bonjour; QR (injected) |
| `mac-android` | macOS app ↔ Android emulator | bridged (below); QR pairing with an injected payload |
| `ipad-android` | iPad simulator ↔ Android emulator | bridged; QR |
| `android-android` | two emulators of the app's AVD (both `-read-only`) | bridged; QR |
| `chain-ipad-ipad-mac` | opt-in: iPad A ↔ iPad B ↔ Mac C (A and C never pair) | real Bonjour; QR |

The chain is not in the default `--pairs`; it runs once (`abc`): A shares its document with B, B pairs with C and shares it onward under its own grant, C edits it, and the edit must reach A through B (PRD «A → B → C then C → A», MANUAL-DEVICE-TESTS 10; `make -C sync e2e APP=lienzo PAIRS=chain-ipad-ipad-mac`).

Every pair pairs through the QR by default. Code (SAS) pairing is on in the apps since 2026-12-17 (Carlos released it
without active-interception tests; REVIEW.md «Code pairing gate»). `--pairing code` drives it for the Bonjour pairs
(`startCode` + `confirm` on both sides); the bridged pairs keep the QR. Comparing codes on two physical devices stays a
manual check.

Each direction (`ab`, then `ba` with the roles swapped) runs the same scenario: seed both libraries (different
content), turn sync on, pair, check that exactly one side proposes (A, which showed the QR) while B waits, offer one
document from A and approve it on B, wait for «Al día», verify, edit on A and
sync, verify, edit on B and sync, verify, sync again and expect zero document bytes, (Libreta, A on the Mac or a
simulator) import a generated PDF of `--big-pdf-mb` (default 20) on A, offer and approve it, then add one stroke and
expect that round to move less than a tenth of the PDF's bytes, pause A and edit on it (B unchanged and no session for
`--pause-wait` seconds), resume and sync, verify, then the offline conflict: share «E2E Conflicto», pause A, edit it on
both sides, resume and sync; both libraries must hold an open review (`mochila_sync_reviews`), neither copy may move,
and both status screens must list «Revisar versiones · E2E Conflicto», again after both apps restart (an Android side is restarted by the
orchestrator: «quit» ends the instrumentation session, `am force-stop` ends the app, and a new session starts it again
on the same library), then the decision: on A «Revisar versiones» → its own version (`ab`) or the other device's (`ba`) → «Aplicar decisión» (screenshot `-review` of the review screen before the tap), sync, and both libraries must hold the chosen version with no open review on either side, again after both apps restart; then revoke (from B in `ab`, from A in `ba`), edit on the other side and
verify that the revoking side did not change. «Qué sincronizar» must show the capacity lines before approval on both
sides (A's offer and B's approval, each screenshotted before the tap); with `--free-mb N` they must show `Libres N MB`,
and an N too small for the document must block approval («Sin espacio»), which ends that direction. An N that fits
the shared notebook but not the big PDF blocks only the PDF's offer: the driver unticks the PDF again (PRD «reduce the
selection and retry»), checks that approval comes back, cancels the draft, and the direction goes on without the stroke
check. Lienzo adds: an agent batch on a board with permission «confirm» (Mac CLI) that must not
travel until accepted, and a move of the selected child board into an unselected parent (B keeps the detached child
with a notice; the destination's title appears neither in B's database nor in its diagnostics), and delete → «Papelera»
→ restore (PRD «Deletion and recovery»): A creates and then deletes the selected child board «E2E Borrador» (`board rm`);
B must hold it in its `trash` table, not lose it; B restores it by its local ID (`trash restore`) and the next round
must bring it back to A with its card. Android sides run those operations through `LienzoE2EOps` in the app process.
The pending-batch check is skipped when A is an emulator (the agent CLI and MCP run on the Mac only). Libreta adds
folders, placement and the «Papelera» (RFC «Adapter obligations», WIRE «Placement», PRD «Deletion and recovery»): A
creates «E2E Carpeta» ⊃ «E2E Subcarpeta» ⊃ «E2E Ubicado» (a notebook with a note) and offers the folder; after B
approves, both libraries must place the folders and the notebook the same way (`libreta_placement`: each item's parent
title). A moves the notebook up to «E2E Carpeta» (`mv`), the move must reach B; A deletes it (`rm`), B must hold it in
its Papelera (`deleted_at` set, no live copy), B restores it (`restore`) and the next round must bring it back to A in
the same folder. Every Libreta comparison also includes the notebook's folder title. Android sides run those operations
through `LibretaE2EOps`.

```
make -C sync e2e APP=libreta PAIRS=mac-ipad,ipad-ipad,mac-android,ipad-android,android-android
make -C sync e2e APP=lienzo PAIRS=mac-ipad E2E_FLAGS="--directions ab --skip-build"
make -C sync e2e APP=libreta PAIRS=mac-android E2E_FLAGS="--inject wrong-pin"   # deliberate failure
make -C sync e2e-low-space PAIRS=mac-ipad,ipad-ipad   # --free-mb 60 --big-pdf-mb 50: block, then reduce and retry
make -C sync e2e-list            # pairs and earlier runs
make -C sync e2e-local-network   # the macOS Local Network grant of the Debug apps (OPEN=1 opens System Settings)
make -C sync e2e-clean KEEP=3    # keep the newest 3 runs
make -C sync e2e-selftest        # the orchestrator against fake devices (no simulators, no emulators)
make -C libreta sync-e2e         # the same as APP=libreta (also lienzo)
```

Results are reported as pass, fail, blocked and skipped separately. A platform that is not available (no simulator of
that name, no AVD, developer tools access disabled, a lock held by another run, a failed build or boot) makes its pairs
**blocked**, not failed. Each platform is prepared on its own, so a failed emulator boot blocks only the pairs with an
Android side. `--strict` fails the run on blocked checks too, and a run where every check is blocked (nothing ran) exits
non-zero even without it.

## Pieces

- `orchestrator.py` (`python3 -I`, standard library only): plan, bridging, step protocol, verification, report. With
  `--driver fake` it runs the scenarios against an in-process fake world, which is how the orchestrator itself is
  tested (`tests/test_orchestrator.py`).
- `build.sh` (CLI, `make <app> ui-build`, the iPad UI test bundle, the debug and androidTest APKs), `macos.sh`,
  `ios_sim.sh`, `android_emu.sh`: one driver per platform (boot, install, run the step test, logs).
- Step tests, one long session per side, synchronized through files:
  - macOS and iPad: `<App>UITests/SyncE2ESteps` and `<App>PadUITests/SyncE2ESteps` (`test_session`), built on the shared
    `apple/SyncE2ESession.swift` (added to the four UI test targets in `App/project.yml`).
  - Android: `androidTest/.../SyncE2ESteps#session`, run with `am instrument -e class … -e mochilaE2E 1`, built on the
    shared `android/SyncE2EDriver.kt` (added to the androidTest source set in `app/build.gradle.kts`).
  - Outside the harness these tests do nothing and pass, so ordinary UI runs are unaffected.

## Step protocol

The orchestrator writes `config.json`, then `cmd-<n>.json` = `{"seq", "step", "args", "timeout"}`; the device answers
`done-<n>.json` = `{"seq", "step", "ok", "out", "error", "screenshot"}` and leaves `shots/<n>-<step>.png`. `ready.json`
says the app is up. The exchange directory is `/private/tmp/mochila-e2e-<run>-<role>-…` for the Mac and the simulators
(the sandboxed macOS UI test runner may only use /private/tmp; simulators share the Mac's file system) and the app's
`files/mochila-e2e` on Android (written and read through `adb … run-as`, debuggable builds only).

| Step | Args | Out |
| --- | --- | --- |
| `enable` | | |
| `showQR` | | `payload` (the QR text) |
| `injectQR` | `payload` | |
| `startCode` | | `code` (six digits shown) |
| `confirm` | `accept` | `code`; fails with the reason shown when pairing fails |
| `peers` | | `pins` of the paired devices |
| `awaiting` | `peer` | `waiting`: this side shows «Esperando a que … elija qué sincronizar» (one proposer per new pair: the QR side proposes, the scanner waits; screenshot `-awaiting`) |
| `offer` | `peer`, `title`, `reduce` | `capacity` (the lines shown before approval), `blocked` when «Sin espacio» (not approved; the draft is cancelled); with `reduce` a blocked offer unticks `title` again and answers `reduced` (`capacity`, `blocked`); on a waiting side it taps «Elegir desde este dispositivo» first |
| `accept` | `peer`, `title` | (wait for the peer's proposal, check the offered item on the read-only «… propone sincronizar» screen, «Aprobar»; no second sheet) |
| `syncNow` | `peer`, `optional` | `skipped` when `optional` and there is no «Sincronizar ahora» (nothing shared) |
| `pause` | `peer`, `paused` | («Pausar» / «Reanudar») |
| `waitUpToDate` | `peer`, `allowPending` | `title` |
| `revoke` | `peer`, `title` | (Apple: deselect and save; Android: «Quitar acceso») |
| `seed`, `edit` | `ops` | Android only: the operations run in the app's process |
| `screenshot` | `name`, `title` | Apple: with `title`, `notice` says whether the «Fuera de la selección» notice (`sync.detached.<doc>`) naming it is on screen |
| `resolve` | `peer`, `title`, `choice` (`mine`, `theirs`, `both`) | `resolved`; waits until «Aplicar decisión» is enabled (not «Esperando la otra versión»), picks the version, screenshots `-review`, applies and waits for the review to close |
| `status`, `quit` | | |

### Edits

Seeds and edits are lists of operations in the apps' CLI syntax (`orchestrator.py` `seeds`/`edits`). On the Mac and the
simulators the libraries are on this Mac's disk, so they run through the app's CLI (`<app> … --home <library>`), the
way agent edits reach a running app. On Android the step test runs the same subset on the Kotlin core inside the app
process (`LibretaE2EOps`, `LienzoE2EOps`).

## Test-environment substitutes (never product behavior)

Everything below is compiled only into Debug builds and active only under `MOCHILA_SYNC_E2E=1` (Android: the system
property `mochila.sync.e2e`, set by the step test before the activity starts).

- **QR**: the shown payload is read from the QR's accessibility value (Apple) or the service state (Android), and the
  scanned payload is typed into `sync.e2e.qrInput` (Apple) or handed to the service (Android): simulators and
  emulators have no camera.
- **Endpoint rewrite**: for emulator NAT the orchestrator replaces the QR's `ep` with the bridged address; the pin,
  challenge and expiry are unchanged, so TLS still checks the real key. `--inject wrong-pin` changes the pin instead and
  must be refused.
- **Fixed listener port and advertised endpoint**: `MOCHILA_SYNC_PORT` / `mochila.sync.port` fixes the listener port
  and `MOCHILA_SYNC_ENDPOINT` / `mochila.sync.endpoint` is the endpoint this device advertises as its own (the QR's
  `ep` and the endpoints it sends in PAIR_HELLO): how the *other* device reaches it through the bridge (an emulator:
  its host forward; the Mac or a simulator seen from an emulator: `10.0.2.2:<port>`). It is never the device's way to
  the other side. `MOCHILA_SYNC_PEER_ENDPOINT` / `mochila.sync.peerEndpoint` is that way: where the paired device
  listens, remembered for every trusted peer (SyncControllerDependencies.peerEndpoint, Environment.peerEndpoint), so
  the device that showed the QR can dial the scanner although no discovery crosses the emulator NAT.
- **Bridging**: emulators sit behind NAT (the host is 10.0.2.2). A Mac or simulator listener is dialed by the emulator at
  `10.0.2.2:<port>`; an emulator listener is reached through `adb -s emulator-NNNN forward tcp:<host port> tcp:<port>`,
  at `127.0.0.1:<host port>` from the Mac and simulators and at `10.0.2.2:<host port>` from the other emulator. Real
  mDNS between emulators and the host is not exercised.
- **Identity file**: the app keeps its sync identity in `<library>/sync-e2e-identity/<app>.p256` instead of the
  Keychain. The Debug macOS app is ad-hoc signed, so every rebuild is a new code identity for the login keychain: reading
  the item an earlier build stored makes SecurityAgent ask «… quiere usar información confidencial…», a modal prompt
  that blocks the app's main thread (the step times out at «enable»). A throwaway library also gets a fresh identity.
- **Free space**: `--free-mb N` sets `MOCHILA_SYNC_FREE_MB` / `mochila.sync.freeMB`.
- **Device name** (Mac side): `MOCHILA_SYNC_DEVICE_NAME=Mac de prueba` replaces the computer name the Mac app gives its
  peers, so the iPad and Android screenshots («Al día con …», device rows, the review subtitle) never show this Mac's
  name; the simulators and emulators already use generic names.
- **Identity across a restart** (Apple sides): `MOCHILA_SYNC_KEY_DIR` names a folder next to the throwaway library
  where the app keeps its sync key, so the offline-conflict restart keeps the pairing (a UI-test launch otherwise
  keeps the key in memory and comes back as a device with a changed key).
- **Diagnostics**: `MOCHILA_SYNC_DIAGNOSTICS` / `mochila.sync.diagnostics` names a file where the controller appends its
  redacted diagnostics lines (SyncDiagnostics). The zero-bytes check reads `bytesIn=` and `bytesOut=` from the last
  `sync session …` line (the SyncSessionSummary counters); without such a line the check is **blocked**, not passed.

What this harness does not cover (Carlos tests it manually): physical Mac, iPad and Android devices on a real LAN and a
phone hotspot, real mDNS for emulators, camera scanning, the local-network permission prompts themselves, «Conservar
ambas» in «Revisar versiones» (the scenario applies «mi versión» or «la otra versión»), restoring from the «Papelera» screen itself (the Lienzo scenario
restores through the CLI or the core, which is what the screen calls),
a chain with an Android side (`chain-ipad-ipad-mac` is Bonjour only) and the big PDF when A is an emulator. These stay covered at engine level (session transcripts and the apps' sync tests).
A blocked `offer` cancels its draft on the Apple driver; the Android driver leaves it (its blocked first offer ends the
direction, and the big PDF is skipped when A is Android).

**One-time setup on the Mac: Local Network.** The simulators do not enforce Local Network privacy, but the Debug macOS
apps do (macOS 15 and later, unsandboxed or not): on first network use they ask «¿Permitir que … busque dispositivos en
las redes locales?», and denied or unanswered they show «Sin acceso a la red local» and sync cannot turn on. Nobody
answers that prompt in an unattended run, so the preflight reads the decision for `dev.<app>.<App>` from
`/Library/Preferences/com.apple.networkextension.plist` and reports the `mac-*` pairs **blocked** with these
instructions unless it was allowed: open System Settings → Privacy & Security → Local Network and turn on Libreta and
Lienzo (or run the Debug app once, turn sync on and answer «Permitir»). `--no-local-network-check` skips the check.
`make -C sync e2e-local-network` prints both apps' decisions (`OPEN=1` also opens that pane). macOS never asks again
after «No permitir»: a denied app can only be turned on there. The rule is keyed by the bundle identifier (no designated
requirement), so the grant survives the ad-hoc signed Debug rebuilds. The apps are not sandboxed, so they need no
`com.apple.security.network.*` entitlements; `NSLocalNetworkUsageDescription` and `NSBonjourServices` (`_mochila._tcp`)
are in both Info.plists (checked by NoNetworkTests and SyncHostTests).

## Verification

After each sync both libraries are copied out (SQLite backup from the library directory on the Mac and simulators;
`adb exec-out run-as … cat` of the database and its WAL on Android) into `db/<nn>-<checkpoint>/`, summarized
(`<role>.summary.json`: notebook pages, element digests and folder title, or board cards, arrows, children and parent, without local
IDs or timestamps) and compared. On the first sync `<app> export` runs on both copies, and `<app> sync status --json`
when the CLI has it (otherwise that check is skipped).

## Artifacts and locks

`sync/e2e-artifacts/<time>/<app>/`: `summary.txt` and `summary.json` (every check, grouped by status, with the step and
device of each failure), `prepare.log`, `logcat-emulator-NNNN.txt`, and per `<pair>/<direction>/`: `steps.log` (the
timeline; QR payloads, pins and this Mac's computer and host names redacted, the names also in `summary.*`), `steps/<n>-<role>-<step>.png` (on macOS only the app's window, never the whole screen), `devices/<role>/` (driver output, `log stream` or
`simctl spawn … log stream`, the xcresult bundle), `diagnostics/<role>.log` (redacted), `db/` and, when a step fails,
`failure.txt` naming the step and device with pointers to the last screenshots and logs.

Disk: the `log stream` captures are info-level and gzipped (`device.log.gz`) when a side stops; a real run first removes
all but the newest 10 runs (`--keep-runs N`, 0 keeps every run; `make -C sync e2e-clean KEEP=n` by hand) and is
blocked when the artifacts volume has less than 5 GB free (`--min-free-gb`). Every `adb` call is bounded
(90 s), so an emulator that stops answering fails the direction and teardown releases the locks.

The Mac and simulator sides hold the shared GUI lock `/private/tmp/lienzo-ui.lock` (the macOS UI test drives the mouse
and keyboard). The harness records its owner (`<pid> <start time>`) in it, so a lock left by an interrupted harness run
is taken over, while other suites' bare `mkdir` locks are only waited for. Ctrl-C or SIGTERM kills each side's driver
process group (xcodebuild, `log stream`, `am instrument`), removes the exchange directories, shuts the emulators down,
releases the locks and exits 130; the Android sides hold `/private/tmp/<app>-android.lock` (the protocol of
libreta/android/app/scripts/emulator-lock.sh). Libreta uses `libreta_e2e` on 5584 and a second instance on 5590; Lienzo uses
`lienzo_e2e` on 5580 and 5582. One instance boots writable; when two are needed both boot `-read-only` (the emulator
refuses a second instance of an AVD otherwise). emulator-5554 is never touched.
