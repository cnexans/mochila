package dev.lienzo.app.sync

import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.FakeSyncService.Scenario
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncServiceAction
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** «Dispositivos» wording and decisions over FakeSyncService's Lienzo scenarios (the screens render these strings). */
class SyncTextTest {
    private fun state(s: Scenario) = FakeSyncService.state(s, "lienzo")
    private val now = FakeSyncService.NOW

    @Test
    fun theStorageCaseOfThePrdBlocksApprovalUntilTheSelectionShrinks() = runBlocking {
        val fake = FakeSyncService(Scenario.PROPOSAL_NO_SPACE, "lienzo")
        val p = fake.state.value.proposals.single()
        assertEquals("Este dispositivo · A descargar 50 MB · Necesita 70 MB · Libres 60 MB", SyncText.capacity(p.local!!))
        assertEquals("Faltan 10 MB en este dispositivo. Reducí la selección o liberá espacio.", SyncText.deficit(p.local!!))
        assertEquals("Sin espacio", SyncText.approveLabel(p))
        fake.perform(SyncServiceAction.ToggleSelection(p.peer, FakeSyncService.uuid(12), incoming = true))
        fake.perform(SyncServiceAction.ToggleSelection(p.peer, FakeSyncService.uuid(13), incoming = true))
        val next = fake.state.value.proposals.single()
        assertNull(SyncText.deficit(next.local!!))
        assertEquals("Revisar acceso", SyncText.approveLabel(next))
    }

    @Test
    fun boardsAndSubboards() {
        val items = FakeSyncService.items("lienzo", false)
        assertEquals("Tesis", items[0].title)
        assertEquals("Tablero y subtableros", SyncText.itemDetail(items[0]))
        assertEquals(listOf(0, 1, 1, 0), items.map { SyncText.depths(items)[it.id] })
        assertEquals("Sincronización desactivada", SyncText.footer(state(Scenario.OFF)).lines().last().substringBefore(" ·"))
        assertTrue(SyncText.footer(state(Scenario.OFF)).endsWith(".lienzo"))
    }

    @Test
    fun statusIsPerDevice() {
        val d = state(Scenario.UP_TO_DATE).devices.single()
        assertEquals("Al día con iPad", SyncText.headline(d, false))
        assertEquals("Último encuentro · hace 1 h", SyncText.lastContact(d, now))
        assertEquals("En la red local", SyncText.sidebarDetail(state(Scenario.SYNCING).devices.single(), false, now))
        // ui/README.md «Textos comunes»: the detail uses the app noun, as on Apple.
        val paused = state(Scenario.PAUSED).devices.single()
        assertEquals("2 tableros esperan el próximo encuentro.", SyncText.statusDetail(paused, now))
        assertEquals("1 tablero espera el próximo encuentro.", SyncText.statusDetail(paused.copy(status = SyncDeviceSummary.Status.Pending(1)), now))
        assertEquals("Abrí la app en iPad y aprobá la selección.", SyncText.statusDetail(d.copy(status = SyncDeviceSummary.Status.AwaitingApproval), now))
        assertEquals("En pausa", SyncText.sidebarDetail(paused, true, now))
        assertEquals("Sin conexión · hace 1 h", SyncText.sidebarDetail(state(Scenario.UNREACHABLE).devices.single(), false, now))
        assertEquals("Quedan 29 días", SyncText.remaining(state(Scenario.TRASH).trash.single().expiresAtMillis, now))
    }

    /** ui/README.md «Textos comunes»: pairing, consent and selection words are Apple's (SyncScreen.swift). */
    @Test
    fun pairingConsentAndSelectionUseApplesWords() {
        assertEquals("Activar sincronización local", SyncText.ENABLE)
        assertEquals("Escanear código QR", SyncText.SCAN_QR)
        assertEquals("Comparar código de verificación", SyncText.COMPARE_CODE)
        assertEquals("Tenés dos minutos para confirmar.", SyncText.CODE_WINDOW)
        assertEquals("Vincular no comparte archivos. Elegí el contenido en el siguiente paso.", SyncText.PAIRING_IS_SAFE)
        assertEquals("Ese código QR no es de Lienzo. Abrí «Vincular dispositivo» en Lienzo en el otro dispositivo.", SyncText.QR_REJECTED)
        assertEquals("Escaneá el código con Lienzo en el otro dispositivo, desde «Vincular dispositivo → Escanear código QR».", SyncText.SCAN_HINT)
        assertEquals("Abrí «Mis dispositivos → Vincular dispositivo» en Lienzo en el otro dispositivo. Conectá ambos a la misma red o al punto de acceso de tu teléfono.", SyncText.PAIR_BODY)
        assertEquals("Recibir de iPad", SyncText.receiveFrom("iPad"))
        assertEquals("Enviar a iPad", SyncText.sendTo("iPad"))
        assertEquals("4 8 2 9 1 3", SyncText.spokenCode(dev.mochila.sync.SyncSasCode.parse("482913")!!))
    }

    @Test
    fun consentIsOffByDefault() {
        assertEquals(SyncConsentState.OFF, SyncServices.service().state.value.consent)
        // Before start() the fallback is inert, never a FakeSyncService (whose scenarios would invent devices).
        assertFalse(SyncServices.service() is dev.mochila.sync.FakeSyncService)
        kotlinx.coroutines.runBlocking { SyncServices.service().perform(dev.mochila.sync.SyncServiceAction.SetEnabled(true)) }
        assertEquals(SyncConsentState.OFF, SyncServices.service().state.value.consent)
        assertNull(SyncServices.decodeQr("https://example.com"))
    }

    @Test
    fun theQrRoundTrips() {
        val m = SyncQrCodec.encode("mochila-sync:fake")
        val s = 4
        val w = m.width * s
        val y = ByteArray(w * w) { i -> if (m[(i % w) / s, (i / w) / s]) 0 else 255.toByte() }
        assertEquals("mochila-sync:fake", SyncQrCodec.decode(y, w, w))
    }

    /** The register decided for Lienzo's sync strings is vos, as the prototypes: no tú imperatives. */
    @Test
    fun syncStringsUseVos() {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null && !File(dir, "src/main/kotlin/dev/lienzo/app/sync").isDirectory && !File(dir, "app/src/main/kotlin/dev/lienzo/app/sync").isDirectory) dir = dir.parentFile
        val root = File(dir, "src/main/kotlin/dev/lienzo/app/sync").takeIf { it.isDirectory } ?: File(dir, "app/src/main/kotlin/dev/lienzo/app/sync")
        val text = root.listFiles()!!.filter { it.extension == "kt" }.joinToString("\n") { it.readText() }
        val strings = Regex("\"((?:[^\"\\\\]|\\\\.)*)\"").findAll(text).map { it.groupValues[1] }.toList()
        val tu = Regex("\\b(Toca|Escribe|Crea|Abre|Selecciona|Elige|Pulsa|Usa|Comprueba|Conecta|Permite|Apunta|Escanea|Aprueba|Reduce|Libera|Actualiza|Revisa|Muestra|Descarga|puedes|tienes|quieres)\\b")
        assertEquals(emptyList<String>(), strings.filter { tu.containsMatchIn(it) })
        assertTrue(strings.any { "Elegí" in it } && strings.any { "Escaneá" in it })
        assertFalse(strings.isEmpty())
    }

    @Test
    fun headlinesMatchTheAppleScreens() {
        val base = FakeSyncService(Scenario.UP_TO_DATE).state.value.devices.single()
        fun err(code: dev.mochila.sync.SyncUserError.Code) =
            base.copy(status = SyncDeviceSummary.Status.Error(dev.mochila.sync.SyncUserError(code = code)))
        // Only an unreadable type asks for an update; other errors ask to check the device.
        assertEquals("Revisá iPad", SyncText.headline(err(dev.mochila.sync.SyncUserError.Code.NO_SPACE), false))
        assertEquals("Actualización necesaria", SyncText.headline(err(dev.mochila.sync.SyncUserError.Code.UNSUPPORTED_TYPE), false))
        assertEquals("Confirmar en iPad", SyncText.headline(base.copy(status = SyncDeviceSummary.Status.AwaitingApproval), false))
        // Fix round 3: this device approved the peer's proposal after its round ended; only a round is missing.
        val approved = base.copy(status = SyncDeviceSummary.Status.AwaitingApproval, approvedHere = true)
        assertEquals("Aprobado · se aplica al próximo encuentro con iPad", SyncText.headline(approved, false))
        assertEquals("Se aplica cuando ambas apps estén abiertas en la misma red.", SyncText.statusDetail(approved, 0))
        // An open «Revisar versiones» is not «Al día».
        val line = dev.mochila.sync.SyncDocumentLine(dev.mochila.sync.WireUuid.random(), "E2E Conflicto", false, inReview = true)
        assertEquals("Revisar versiones con iPad", SyncText.headline(base.copy(synchronized = listOf(line)), false))
        assertEquals("Al día con iPad", SyncText.headline(base.copy(synchronized = listOf(line.copy(inReview = false))), false))
    }

    @Test
    fun libraryRootsReadAsTheWholeLibraryAndTheQrShowsItsDeadline() {
        val p = FakeSyncService(Scenario.PROPOSAL_READY).state.value.proposals.single()
        val lib = (p.incoming + p.outgoing).first().copy(kind = dev.mochila.sync.SyncRootKind.LIBRARY, title = "library", parent = null, selected = true)
        assertEquals("Toda la biblioteca", SyncText.itemTitle(lib))
        val scope = SyncText.confirmScope(p.copy(incoming = listOf(lib), outgoing = emptyList()))
        assertTrue(scope, scope.startsWith("Toda la biblioteca, incluido el contenido futuro."))
        assertTrue(scope.contains("aprobá también en ${p.peerName}"))
        assertEquals("Vence en 2:00", SyncText.expiry(120_000))
        assertEquals("Vence en 0:01", SyncText.expiry(1))
        assertTrue(SyncText.expiry(0).startsWith("La vinculación venció"))
    }

    /** Review round 2: the review baseline, the confirmation copy, the scope name and the completion notice. */
    @Test
    fun reviewFollowsTheGrantAndTheOverviewNamesTheScope() {
        val p = FakeSyncService(Scenario.PROPOSAL_READY).state.value.proposals.single()
        val folder = FakeSyncService.uuid(10)
        val top = FakeSyncService.uuid(13)
        val all = p.copy(incoming = p.incoming.map { it.copy(selected = true) })
        assertTrue("beyond an empty grant", SyncText.needsReview(all, emptySet()))
        assertFalse("a granted folder covers its documents", SyncText.needsReview(all, setOf(folder, top)))
        val narrowed = all.copy(incoming = all.incoming.map { if (it.id == top) it.copy(selected = false) else it })
        assertFalse("narrowing is saved at once", SyncText.needsReview(narrowed, setOf(folder, top)))
        val fromPeer = all.copy(approvedRemotely = true)
        assertTrue("a peer's proposal is always reviewed", SyncText.needsReview(fromPeer, setOf(folder, top)))
        assertFalse(SyncText.confirmScope(fromPeer).contains("aprobá también"))
        assertTrue(SyncText.proposalNotice(fromPeer).startsWith("iPad propone sincronizar: "))

        val lib = all.incoming.first().copy(kind = dev.mochila.sync.SyncRootKind.LIBRARY)
        assertEquals("Sin acceso a documentos", SyncText.scopeName(emptyList()))
        assertEquals("Toda la biblioteca", SyncText.scopeName(listOf(lib)))
        val f = all.incoming.first { it.id == folder }
        assertEquals(f.title, SyncText.scopeName(listOf(f)))
        assertEquals("Selección individual", SyncText.scopeName(listOf(f, all.incoming.first { it.id == top })))
        assertEquals("Sincronización completada.", SyncText.completion(SyncDeviceSummary.Status.Syncing(1, 2), SyncDeviceSummary.Status.UpToDate))
        assertNull(SyncText.completion(SyncDeviceSummary.Status.Pending(1), SyncDeviceSummary.Status.UpToDate))
        // The app noun, like Apple and ui/README.md («2 tableros esperan…»), never «documentos».
        assertEquals("1 tablero", SyncText.documents(1))
        assertEquals("3 tableros", SyncText.documents(3))
        assertFalse("no code pairing offered while it is off", SyncText.scannerUnavailable(false).contains("Comparar código de verificación"))
        assertTrue(SyncText.scannerUnavailable(true).contains("Comparar código de verificación"))
    }

    /** PRD «Existing libraries»: look-alikes are named before approving and stay separate until linked. */
    @Test
    fun possibleDuplicatesAreNamedAndLinkedOnlyWhenChosen() = runBlocking {
        val c = dev.mochila.sync.SyncDuplicateCandidate(
            dev.mochila.sync.WireUuid.random(), dev.mochila.sync.WireUuid.random(), dev.mochila.sync.SyncRootKind.DOCUMENT, "Física I", "física i",
        )
        assertEquals("Física I: en este dispositivo y en iPad", SyncText.duplicate(c, "iPad"))
        assertEquals("Quedarán dos documentos independientes.", SyncText.duplicateOutcome(false))
        val fake = FakeSyncService(Scenario.PROPOSAL_READY)
        val peer = fake.state.value.proposals.single().peer
        fake.perform(SyncServiceAction.SetDuplicateLink(peer, c.remote, true))
        assertEquals(setOf(c.remote), fake.state.value.proposals.single().linked)
        fake.perform(SyncServiceAction.SetDuplicateLink(peer, c.remote, false))
        assertTrue(fake.state.value.proposals.single().linked.isEmpty())
    }

    /** Fix round 2 twins of libreta's SyncTextTest: Apple's words, «Guardar» for a narrowing, GB free space. */
    @Test
    fun sameWordsAsAppleForConsentPairingAndNarrowing() {
        assertEquals("Lienzo puede sincronizar tu biblioteca con tus otros dispositivos en la misma red local o en el punto de acceso de tu teléfono. Sin cuentas ni nube.", SyncText.CONSENT_BODY)
        assertEquals("Esperando la confirmación en iPad…", SyncText.awaitingPeer("iPad"))
        assertEquals("Ya aprobaste esta selección. Se aplica al próximo encuentro con iPad.", SyncText.waitingRemoteNotice("iPad"))
        val p = state(Scenario.PROPOSAL_READY).proposals.single()
        assertEquals("Guardar", SyncText.approveLabel(p, (p.incoming + p.outgoing).map { it.id }.toSet()))
        assertEquals("Revisar acceso", SyncText.approveLabel(p, emptySet()))
        assertEquals("Libres 20,5 GB", "Libres " + SyncText.freeFigure(20_587))
        assertEquals("Biblioteca local de este dispositivo\nVinculá un dispositivo para sincronizar", SyncText.footer(state(Scenario.NO_DEVICES)))
    }

    /** Fix round 3: Apple's pairing titles, the platform named once, a way out of a QR shown for a Mac. */
    @Test
    fun pairingUsesAppleTitlesAndNamesThePlatformOnce() {
        assertEquals("Vincular dispositivo", SyncText.pairingTitle(dev.mochila.sync.SyncPairingState.Idle, scanning = false))
        assertEquals("Escanear código QR", SyncText.pairingTitle(dev.mochila.sync.SyncPairingState.Idle, scanning = true))
        assertEquals("Escaneá este código", SyncText.pairingTitle(dev.mochila.sync.SyncPairingState.ShowingQr("x", 0), scanning = false))
        assertEquals("¿Vincular iPad?", SyncText.pairingTitle(dev.mochila.sync.SyncPairingState.ApprovingPeer("iPad", dev.mochila.sync.SyncPlatform.IPAD), scanning = false))
        assertEquals("iPad quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante.", SyncText.pairingRequest("iPad", "iPad"))
        assertEquals("Mi Mac (Mac) quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante.", SyncText.pairingRequest("Mi Mac", "Mac"))
        assertEquals("Si el otro dispositivo es una Mac, mostrá el código en la Mac o usá «Comparar código de verificación».", SyncText.QR_FOR_MAC)
        assertTrue(SyncText.pairingInProgress(dev.mochila.sync.SyncPairingState.ApprovingPeer("iPad", dev.mochila.sync.SyncPlatform.IPAD)))
        assertFalse(SyncText.pairingInProgress(dev.mochila.sync.SyncPairingState.Idle))
    }

    /** Fix round 3: saving nothing for a new pair says the other device can choose instead (Apple twin). */
    @Test
    fun anEmptyFirstSelectionPointsToTheOtherDevice() {
        assertEquals(
            "No se sincroniza nada con iPad. Si preferís elegir desde iPad, tocá «Elegir desde este dispositivo» allí.",
            SyncText.emptyScopeNewPair("iPad"),
        )
    }
}

