# Manual device tests · personal sync 0.2.0

This guide is for Carlos's runs on physical devices. Automated runs cannot cover these checks: real Wi-Fi and hotspots, local-network prompts, camera QR scanning, NSD between phones, real low disk and traffic captures. Automated coverage ends at localhost TLS between the Swift and Kotlin peers (`make -C sync interop`, `make -C libreta sync-interop`, `make -C lienzo sync-interop`) and at the simulator harness (`make -C sync e2e`). The [PRD](PRD.md) acceptance scenarios are the checklist. [CHANGES](CHANGES.md) lists what is known to be incomplete. Read «Known gaps» first so expected failures are not filed as new bugs.

## Devices and builds

| Role | Device | App builds |
| --- | --- | --- |
| Mac | The development Mac, macOS 14+ | `make -C libreta install-app`, `make -C lienzo install` (Release in `~/Applications`) |
| iPad A | A real iPad, iPadOS 17+ | Libreta: open `libreta/App/Libreta.xcodeproj`, scheme `LibretaPad`, choose the device, Run. Lienzo: `make -C lienzo ipad-device IPAD_TEAM=<team>` |
| Android A | Android tablet or phone, Android 14+ (minSdk 34) | `cd libreta/android && ./gradlew :app:assembleDebug`, then `adb -s <serial> install -r app/build/outputs/apk/debug/app-debug.apk`. Same for `lienzo/android` |
| Android B or iPad B | A second phone or tablet | Only needed for A → B → C, client-to-client hotspot and Android ↔ Android |

Record the commit (`git rev-parse --short HEAD`) and each OS version. Use throwaway libraries, never real notes: on the Mac set `LIBRETA_HOME` or `LIENZO_HOME` to an empty folder before launch, and on mobile start with a fresh install. Never use the e2e hooks (`MOCHILA_SYNC_E2E`) on devices. They are simulator substitutes.

Networks:

- **Home LAN**: an ordinary Wi-Fi router.
- **Hotspot**: a phone hotspot with mobile data off.
- **Isolated network** (optional): a guest network with client isolation.

## What to record for every step

1. Pass, fail or blocked, with one sentence of what you saw.
2. A screenshot of «Mis dispositivos» (Libreta) or «Dispositivos» (Lienzo) on both devices after each round: the status line, «Al día con …» and the last-contact times.
3. Logs from the failing step, as plain text, for any failure:
   - Mac: `log stream --predicate 'subsystem CONTAINS "mochila" OR process == "Libreta" OR process == "Lienzo"' > mac.log`
   - iPad: Console.app with the device selected, filtered by process.
   - Android: `adb -s <serial> logcat -v time > android.log`.
   Diagnostics are redacted: they show peer and document tags, never names or contents. Check this too: a title or a file name in any sync log line is a bug.
4. For traffic checks, a capture: Wireshark or `tcpdump -i en0 -w run.pcap 'tcp or udp port 5353'` on the Mac, or PCAPdroid on Android.
5. File results under `sync/e2e-artifacts/manual/<date>/<scenario>/`. That folder is gitignored, so summarize the results in a CHANGES.md entry.

## Setup once per pair

1. Install both apps from the same commit on both devices.
2. Open «Mis dispositivos» on both. Nothing should be advertised yet. The capture shows no `_mochila._tcp` queries.
3. Tap «Activar sincronización local» on both. On iPad, accept the local-network prompt. Record the wording and whether denying it is explained separately from network isolation.
4. On one device, tap «Vincular dispositivo → Mostrar código QR». On the device with a camera, tap «Vincular dispositivo → Escanear código QR» and scan that code. Code (SAS) pairing is enabled on every platform since 2026-12-17: on two devices without a camera (Mac ↔ Mac), tap «Vincular dispositivo → Comparar código de verificación» on both (the same label on Apple and Android), check that both show the same six digits and confirm on both. Try it at least once on Mac ↔ Mac and once on iPad ↔ Android and record the result.
5. Confirm on both screens. Both devices now list each other.

## Scenarios (PRD «Acceptance scenarios»)

Run each one in both directions and on every platform pair you have: Mac ↔ iPad, Mac ↔ Android, iPad ↔ Android, Android ↔ Android.

### 1. Different libraries

1. Create a folder «Curso» with two notebooks on device A. On device B, create an unrelated notebook «Privada».
2. On A, select only one notebook for B. The selection screen should start with nothing selected and show the incoming and outgoing selection, the download size and the free space.
3. Approve on both devices. Check: B shows the notebook, and «Privada» never appears on A.
4. Edit on B (add a stroke and a page), return to A, and wait for the round or tap «Sincronizar ahora». Check: the edits are on A.
5. Revoke from B. Edit on A. Check: B does not change.
6. Repeat, but revoke from A this time.
7. Record the time from foreground entry to «Al día con …».

Lienzo: the same steps with one board root, then once more with the whole library selected. Check: the whole-library selection keeps syncing after the first round, in both directions (fixed in fix-1). Deleting or moving a child board must converge in the next round with no conflict left on either side.

### 2. Offline conflict

1. With a notebook synced, turn Wi-Fi off on both devices. Edit the same page differently on each.
2. Restart both apps. Turn Wi-Fi back on.
3. Expected: the round opens «Revisar versiones» for that document on both devices with both versions, and other documents keep syncing. Neither head moves until a choice is made. Record what the screen shows.
4. Retry twice. Check: neither device gains an extra copy of the notebook.

### 3. Adapter compatibility

1. Sync notebooks that contain each element kind (ink, text, math, image, PDF background) from Apple to Android, then from Android to Apple. Open each one and compare it page by page.
2. Lienzo: sync boards with each card kind and connections, then compare.
3. Unsupported type: this needs a build with an extra type and cannot be reproduced on release builds. Skip it and mark it blocked.

### 4. Consent and pause

1. Fresh install with the capture running and the app open. Before consent: no mDNS for `_mochila._tcp`, no listener (`lsof -iTCP -sTCP:LISTEN | grep -i -e libreta -e lienzo` on the Mac), and no TLS.
2. After consent, background the app. Within a few seconds advertising, browsing and the listener stop.
3. Tap «Pausar». Check: no traffic. Tap «Sincronizar ahora» on one device. Check: exactly one round runs, then traffic stops and pause stays on.
4. Deny the local-network permission (iPad Settings → Privacy → Local Network). Check: the app explains it and sends no traffic.
5. Withdraw consent with «Desactivar sincronización». Check: traffic stops.

### 5. Board move (Lienzo) and notebook move (Libreta)

Lienzo:

Moves travel without move groups (accepted exception pending sign-off, REVIEW.md «Lienzo board moves without move groups»).

1. Move a synced board under a parent that the peer has not selected.
2. Sync. Check: the peer keeps the board at its root and shows «… salió de la selección en …». It never shows the destination title.
3. Edit the board on both devices and sync. Check: the edits stay on each device.
4. Move the board back under the selected parent and sync. Check: the peer places it under that parent again, with the edits made on the sender.

Libreta (scope exits since fix-2):

5. Share a folder that holds a notebook. Move the notebook out of that folder into a folder the peer has not selected, or to the library root when the root is not shared.
6. Sync. Check: the peer keeps the notebook detached at its root with «… salió de la selección en …». It never shows the destination folder's title.
7. Move the notebook back into the shared folder and sync. Check: the peer places it in that folder again, with the edits made on the sender. Edits made on the peer while the notebook was detached are overwritten without a review (see «Known gaps»).

### 6. Temporary storage

1. On the receiver, fill the disk until about 60 MB is free. A large file in Downloads works.
2. Offer a selection of about 50 MB, for example a notebook with a large PDF.
3. Check: the selection screen names the device that lacks space and shows the deficit. The transfer does not start.
4. Reduce the selection and retry. Free space and retry again.
5. Both platforms show the needed and free space of both devices before approval; a peer that has not reported its free space shows it as unknown. The binding check is CAPACITY inside the round. Record which screen blocks.

### 7. Two platforms, internet disconnected

1. Use a router with its WAN unplugged, or a hotspot with mobile data off.
2. Pair, then sync in both directions.
3. Turn Wi-Fi off and reopen the synced notebooks or boards. Check: they are editable.
4. Sync again with nothing changed. Check: the round moves zero document bytes. Use the capture size, or `libreta sync status` on a CLI copy.

### 8. Phone hotspot

1. Host ↔ client: the phone that runs the hotspot syncs with a tablet joined to it.
2. Client ↔ client: two devices joined to the same hotspot.
3. If the hotspot blocks client-to-client traffic, record the message shown. Check: queued edits survive switching to another network.

### 9. Existing libraries

1. Give both devices a notebook or board with the same title but different content, plus unrelated items.
2. Select the folder on one device. Check: nothing unrelated is touched, and the same-title items stay separate.
3. On the device that receives the proposal, «Qué sincronizar» lists the same-title items under «Posibles duplicados», each with «Vincular» and «Mantener separados» (separate by default). Approve once with «Mantener separados» and once with «Vincular». Check: separate items stay two documents; a linked item keeps its local content, and the next round opens «Revisar versiones» for it on both devices with both histories kept (no silent merge). Record what each device shows. The CLI equivalent is `lienzo sync duplicates|link`.

### 10. A → B → C, then C → A

1. Sync a notebook A → B. Turn A off. Sync B → C.
2. Edit on C. Turn B off, turn A on, and sync C → A.
3. Check: A converges, there are no duplicate notebooks, and no round repeats forever. Watch for 2 minutes with both apps open.

### 11. One pen stroke on a 200 MB PDF

1. Import a PDF of about 200 MB into a synced notebook and let it sync once.
2. Add one stroke. Sync and measure the bytes of that round from the capture.
3. Check: a few KB, not about 200 MB.
4. Record the measured peak memory of the receiver: Xcode Debug navigator on iPad, Android Studio profiler on Android. Only manifests are held in memory; staged assets are hashed in 1 MiB chunks (fix 6032968), so there is no expected figure yet: write down what you measure.

### 12. Concurrent edits or edit versus delete

1. Edit a notebook on A and delete it on B, both offline. Reconnect.
2. Check: nothing is lost silently. Today you should see a conflict, with the deleted copy recoverable from the Papelera on B.
3. Restore it from the Papelera. Check: the restored notebook syncs back.

### 13. Cancellation, low storage or crash

1. During a large transfer, tap «Cancelar». On the next attempt, force-quit the receiver mid-transfer (iPad app switcher, or `adb shell am force-stop <package>`).
2. Reopen. Check: the receiver has either the previous version or the complete new one, never a partial notebook. On retry the transfer resumes and creates no duplicate.

### 14. App or scope unauthorized

1. Pair Libreta on two devices, then open Lienzo on one of them. Check: Lienzo does not trust the Libreta pairing without its own consent.
2. With a narrow selection, search the receiver's logs and UI for any title or file name outside the selection. None may appear.
3. Lienzo: with two peers that have different selections, one peer may learn the logical ID of a board selected for the other peer, but never its title or content. This is the accepted exception in REVIEW.md «Cross-peer logical IDs in shared revisions», listed under «Known gaps». Record whether any title leaks, and whether a board selected only for the other peer ever appears on this peer.

### 15. Forget and revoke without contact

1. Turn device B off. On A, tap «Olvidar dispositivo». Turn B on. Check: A refuses B, and B shows an error or unreachable state, not a silent sync.
2. Content that was already received stays on both devices.

## Known gaps on this commit (expected results, not new bugs)

Fixed in fix-1 and no longer expected to fail: moving a notebook to the library root propagates; the Lienzo whole-library selection survives later rounds; Android shows Unreachable and Pending device states; unticking part of a peer's proposal narrows it; the real controllers fill «Fuera de la selección» (Lienzo cards that reference boards outside the selection). File any of these as a new bug.

- Since fix-2, divergence opens «Revisar versiones» in the same round (WIRE «Session engine» 10). The duplicates preview is listed with a peer's proposal; «Vincular» keeps both histories, and the round after the approval opens «Revisar versiones» for the linked document on both devices (SyncControllerTests, Swift controller).
- Lienzo: a link target selected only for another peer stays visible to this peer by logical ID (never its title or content), as accepted in REVIEW.md «Cross-peer logical IDs in shared revisions». Since fix2-lienzo a peer cannot use such an ID to pull that board into its own selection.
- Lienzo has no per-peer projection, and moves have no move group: the parts of a move commit separately. Since fix round 1 (2026-12-17), a source-only move sends an `exit`: the peer keeps the child detached at its root with a notice.
- Libreta relink after a scope exit (review fix 3): edits made to a detached copy are kept. When the other device moves the notebook back into the shared folder, a copy with detached edits stays where it is (its device shows the change as pending) until it is moved back into the folder there too; then «Revisar versiones» opens. A copy with no detached edits moves back at once.
- Libreta with three devices: a notebook that leaves the A–B selection but stays in the A–C selection sends no «salió de la selección» to B (one revision serves every peer). B keeps it in the shared folder, and B's later edits to it do not reach A.
- Code (SAS) pairing is on on Apple and Android since 2026-12-17, released without active-interception tests (accepted risk, REVIEW.md «Code pairing gate»). It has only in-process tests: comparing codes between two physical devices, especially Mac ↔ Mac, is still to be tried here. While sync is paused a device does not browse, so its code screen can only be dialed.

## Reporting

Add a dated entry to [CHANGES.md](CHANGES.md) under a «Manual device runs» heading (add the heading with the first run). Include the devices and OS versions, the commit and one line per scenario and direction: pass, fail with a link to the artifact folder, or blocked with the reason. File each failure as its own short note with steps to reproduce and attached logs. Use the redacted diagnostics only, never library files.
