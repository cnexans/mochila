package dev.libreta.app.sync

import com.google.zxing.common.BitMatrix
import dev.libreta.app.LibraryFilter
import dev.libreta.app.LibraryState
import dev.libreta.app.parentFilter
import dev.libreta.app.syncFilter
import dev.libreta.app.syncRoute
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

/** «Mis dispositivos» wording and decisions over FakeSyncService's scenarios (the screens render these strings). */
class SyncTextTest {
    private fun state(s: Scenario) = FakeSyncService.state(s, "libreta")
    private val now = FakeSyncService.NOW

    @Test
    fun theStorageCaseOfThePrdBlocksApproval() {
        // 60 MB free, 50 MB download, 70 MB peak: 10 MB missing on this device.
        val p = state(Scenario.PROPOSAL_NO_SPACE).proposals.single()
        val local = p.local!!
        assertEquals("Este dispositivo · A descargar 50 MB · Necesita 70 MB · Libres 60 MB", SyncText.capacity(local))
        assertEquals("Faltan 10 MB en este dispositivo. Reducí la selección o liberá espacio.", SyncText.deficit(local))
        assertNull(SyncText.deficit(p.remote!!))
        // The read-only approval of a peer's proposal cannot reduce it: it asks the proposer (Apple's words).
        assertEquals("Faltan 10 MB en este dispositivo. Liberá espacio o pedí a iPad que reduzca la selección.", SyncText.deficit(local, "iPad"))
        assertEquals("Faltan 10 MB en iPad. Pedí a iPad que reduzca la selección o libere espacio.",
            SyncText.deficit(local.copy(deviceName = "iPad"), "iPad"))
        assertEquals("Sin espacio", SyncText.approveLabel(p))
        assertFalse(p.canApprove)
    }

    @Test
    fun reducingTheSelectionEnablesApproval() = runBlocking {
        val fake = FakeSyncService(Scenario.PROPOSAL_NO_SPACE)
        val p = fake.state.value.proposals.single()
        // Unselect «Álgebra» (15 MB) and «Diario» (5 MB): 30 MB download, 50 MB peak, fits in 60.
        fake.perform(SyncServiceAction.ToggleSelection(p.peer, FakeSyncService.uuid(12), incoming = true))
        fake.perform(SyncServiceAction.ToggleSelection(p.peer, FakeSyncService.uuid(13), incoming = true))
        val next = fake.state.value.proposals.single()
        assertNull(SyncText.deficit(next.local!!))
        assertEquals("Revisar acceso", SyncText.approveLabel(next))
        assertTrue(next.canApprove)
    }

    @Test
    fun anEmptySelectionSavesWithoutSyncing() {
        val p = state(Scenario.PROPOSAL_EMPTY).proposals.single()
        assertEquals(0, SyncText.selectedCount(p))
        assertEquals("Guardar sin sincronizar", SyncText.approveLabel(p))
        assertEquals(state(Scenario.PROPOSAL_READY).proposals.single().let(SyncText::approveLabel), "Revisar acceso")
    }

    @Test
    fun theFooterReplacesSinSincronizacion() {
        // Apple's SyncFooter words (fix round 2: same words on both platforms).
        assertEquals("Biblioteca local de este dispositivo\nSincronización desactivada · se comparte con .libreta", SyncText.footer(state(Scenario.OFF)))
        assertEquals("Biblioteca local de este dispositivo\nSin acceso a la red local · se comparte con .libreta", SyncText.footer(state(Scenario.PERMISSION_DENIED)))
        assertEquals("Biblioteca local de este dispositivo\nVinculá un dispositivo para sincronizar", SyncText.footer(state(Scenario.NO_DEVICES)))
        assertEquals("Biblioteca local de este dispositivo\nSincroniza con tus dispositivos en la red local", SyncText.footer(state(Scenario.UP_TO_DATE)))
    }

    /** Fix round 2: a draft that only narrows the active grant saves at once, so it says «Guardar», as Apple. */
    @Test
    fun aNarrowingSavesWithoutPromisingAReview() {
        val p = state(Scenario.PROPOSAL_READY).proposals.single()
        val all = (p.incoming + p.outgoing).map { it.id }.toSet()
        assertFalse(SyncText.needsReview(p, all))
        assertEquals("Guardar", SyncText.approveLabel(p, all))
        assertEquals("Revisar acceso", SyncText.approveLabel(p, emptySet()))
    }

    /** Fix round 2: Apple's wording for consent, the code comparison, the wait for the peer and its approval. */
    @Test
    fun pairingAndConsentUseApplesWords() {
        assertEquals("Libreta puede sincronizar tu biblioteca con tus otros dispositivos en la misma red local o en el punto de acceso de tu teléfono. Sin cuentas ni nube.", SyncText.CONSENT_BODY)
        assertEquals("Hasta que la actives, Libreta no busca, anuncia ni recibe nada en la red.", SyncText.CONSENT_DETAIL)
        assertEquals("Vincular iPad", SyncText.pairTitle("iPad"))
        assertEquals("Vincular dispositivo", SyncText.pairTitle(null))
        assertEquals("Comprobá que los códigos coincidan en ambos dispositivos.", SyncText.CODES_MATCH)
        assertEquals("Esperando la confirmación en iPad…", SyncText.awaitingPeer("iPad"))
        val p = state(Scenario.PROPOSAL_READY).proposals.single()
        assertEquals("Qué sincronizar", SyncText.selectionTitle(p))
        assertEquals("Qué sincronizar", SyncText.selectionTitle(p.copy(approvedLocally = true, approvedRemotely = false)))
        assertEquals("Ya aprobaste esta selección. Se aplica al próximo encuentro con iPad.", SyncText.waitingRemoteNotice("iPad"))
    }

    /** Fix round 2: free space above 9999 MB reads in GB with one decimal, never five-digit MB. */
    @Test
    fun largeFreeSpaceReadsInGigabytes() {
        assertEquals("9999 MB", SyncText.freeFigure(9_999))
        assertEquals("20,5 GB", SyncText.freeFigure(20_587))
        assertEquals("iPad · A descargar 1 MB · Necesita 2 MB · Libres 25,2 GB",
            SyncText.capacity(dev.mochila.sync.SyncCapacitySummary("iPad", 1, 2, 25_207, true)))
        assertEquals("2 MB", SyncText.megabytes(1_500_000))
    }

    @Test
    fun deviceStatusAndHeadline() {
        fun d(s: Scenario) = state(s).devices.single()
        assertEquals("Al día con iPad", SyncText.headline(d(Scenario.UP_TO_DATE), false))
        assertEquals("Sincronizando…", SyncText.headline(d(Scenario.SYNCING), false))
        assertEquals("pending changes win over the pause, as on Apple", "Cambios pendientes", SyncText.headline(d(Scenario.PAUSED), true))
        assertEquals("iPad está sin conexión", SyncText.headline(d(Scenario.UNREACHABLE), false))
        assertEquals("Actualización necesaria", SyncText.headline(d(Scenario.UNSUPPORTED_TYPE), false))
        // The last contact is per device: never «todos al día».
        assertEquals("Último encuentro · hace 1 h", SyncText.lastContact(d(Scenario.UP_TO_DATE), now))
        assertEquals("Sin encuentros todavía", SyncText.lastContact(d(Scenario.UP_TO_DATE).copy(lastContactMillis = null), now))
    }

    /** ui/README.md «Textos comunes»: the same words as Apple's SyncText.statusDetail and sidebarDetail. */
    @Test
    fun detailAndSidebarUseApplesWords() {
        fun d(s: Scenario) = state(s).devices.single()
        assertEquals("2 libretas esperan el próximo encuentro.", SyncText.statusDetail(d(Scenario.PAUSED), now))
        assertEquals("1 libreta espera el próximo encuentro.",
            SyncText.statusDetail(d(Scenario.PAUSED).copy(status = SyncDeviceSummary.Status.Pending(1)), now))
        assertEquals("Abrí la app en iPad y aprobá la selección.",
            SyncText.statusDetail(d(Scenario.UP_TO_DATE).copy(status = SyncDeviceSummary.Status.AwaitingApproval), now))
        assertEquals("Mantené ambas apps abiertas.", SyncText.statusDetail(d(Scenario.SYNCING), now))
        assertEquals("Elegí contenido para empezar.",
            SyncText.statusDetail(d(Scenario.UP_TO_DATE).copy(status = SyncDeviceSummary.Status.NoSelection), now))
        assertEquals("Último encuentro · hace 1 h", SyncText.statusDetail(d(Scenario.UP_TO_DATE), now))
        assertEquals("Actualizá la app para sincronizar este documento. Ambas versiones siguen intactas.",
            SyncText.statusDetail(d(Scenario.UNSUPPORTED_TYPE), now))

        assertEquals("En la red local", SyncText.sidebarDetail(d(Scenario.UP_TO_DATE), false, now))
        assertEquals("En la red local", SyncText.sidebarDetail(d(Scenario.SYNCING), false, now))
        assertEquals("En pausa", SyncText.sidebarDetail(d(Scenario.PAUSED), true, now))
        assertEquals("Sin conexión · hace 1 h", SyncText.sidebarDetail(d(Scenario.UNREACHABLE), false, now))
        assertEquals("Sin conexión", SyncText.sidebarDetail(d(Scenario.UNREACHABLE).copy(lastContactMillis = null), false, now))
        assertEquals("Requiere atención", SyncText.sidebarDetail(d(Scenario.UNSUPPORTED_TYPE), false, now))
        assertEquals("En la red local · ${SyncText.documents(d(Scenario.UP_TO_DATE).documents)}", SyncText.deviceRow(d(Scenario.UP_TO_DATE), false, now))
    }

    @Test
    fun timesAndSizes() {
        assertEquals("hace un momento", SyncText.ago(now - 30_000, now))
        assertEquals("hace 5 min", SyncText.ago(now - 5 * 60_000, now))
        assertEquals("hace 1 día", SyncText.ago(now - 30 * 3_600_000L, now))
        assertEquals("hace 3 días", SyncText.ago(now - 3 * 86_400_000L, now))
        val t = state(Scenario.TRASH).trash.single()
        assertEquals("Quedan 29 días", SyncText.remaining(t.expiresAtMillis, now))
        assertEquals("Queda 1 día", SyncText.remaining(now + 3_600_000, now))
        assertEquals("30 MB", SyncText.megabytes(30 * FakeSyncService.MB))
        assertEquals("1 MB", SyncText.megabytes(1))
        assertEquals("0 MB", SyncText.megabytes(0))
    }

    @Test
    fun itemsIndentUnderTheirFolder() {
        val items = FakeSyncService.items("libreta", false)
        val depths = SyncText.depths(items)
        assertEquals(listOf(0, 1, 1, 0), items.map { depths[it.id] })
        assertEquals("Carpeta y subcarpetas", SyncText.itemDetail(items[0]))
        assertEquals("30 MB", SyncText.itemDetail(items[1]))
    }

    /** ui/README.md «Textos comunes»: pairing, consent and selection words are Apple's (SyncScreen.swift). */
    @Test
    fun pairingConsentAndSelectionUseApplesWords() {
        assertEquals("Activar sincronización local", SyncText.ENABLE)
        assertEquals("Escanear código QR", SyncText.SCAN_QR)
        assertEquals("Comparar código de verificación", SyncText.COMPARE_CODE)
        assertEquals("Tenés dos minutos para confirmar.", SyncText.CODE_WINDOW)
        assertEquals("Vincular no comparte archivos. Elegí el contenido en el siguiente paso.", SyncText.PAIRING_IS_SAFE)
        assertEquals("Ese código QR no es de Libreta. Abrí «Vincular dispositivo» en Libreta en el otro dispositivo.", SyncText.QR_REJECTED)
        assertEquals("Escaneá el código con Libreta en el otro dispositivo, desde «Vincular dispositivo → Escanear código QR».", SyncText.SCAN_HINT)
        assertEquals("Abrí «Mis dispositivos → Vincular dispositivo» en Libreta en el otro dispositivo. Conectá ambos a la misma red o al punto de acceso de tu teléfono.", SyncText.PAIR_BODY)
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
        assertTrue(SyncServices.service().state.value.devices.isEmpty())
    }

    @Test
    fun aScannedTextThatIsNotAPairingCodeIsRejected() {
        assertNull(SyncServices.decodeQr("https://example.com"))
        assertNull(SyncServices.decodeQr(""))
    }

    @Test
    fun theQrRoundTrips() {
        val text = "mochila-sync:fake"
        val m: BitMatrix = SyncQrCodec.encode(text)
        assertTrue(m.width >= 21)
        // Scale each module to 4×4 pixels as a camera would see it, then read it back from the luminance plane.
        val scale = 4
        val w = m.width * scale
        val h = m.height * scale
        val y = ByteArray(w * h) { i -> if (m[(i % w) / scale, (i / w) / scale]) 0 else 255.toByte() }
        assertEquals(text, SyncQrCodec.decode(y, w, h))
        assertNull(SyncQrCodec.decode(ByteArray(w * h) { 255.toByte() }, w, h))
    }

    @Test
    fun syncFiltersRouteAndGoBackToTheDeviceList() {
        val pin = FakeSyncService.IPAD.value
        assertEquals(LibraryFilter.Device(pin), syncFilter(syncRoute(LibraryFilter.Device(pin))))
        assertEquals(LibraryFilter.Pair, syncFilter(syncRoute(LibraryFilter.Pair)))
        assertEquals(LibraryFilter.Devices, syncFilter(syncRoute(LibraryFilter.Devices)))
        assertEquals(LibraryFilter.Devices, parentFilter(LibraryState(filter = LibraryFilter.Pair)))
        assertEquals(LibraryFilter.Devices, parentFilter(LibraryState(filter = LibraryFilter.Device(pin))))
        assertEquals(LibraryFilter.All, parentFilter(LibraryState(filter = LibraryFilter.Devices)))
        assertTrue(LibraryFilter.Devices.isSync && LibraryFilter.Pair.isSync && LibraryFilter.Device(pin).isSync)
        assertFalse(LibraryFilter.Trash.isSync || LibraryFilter.All.isSync)
    }

    @Test fun drawerCopyMatchesApple() {
        assertEquals("1 libreta", SyncText.documents(1))
        assertEquals("3 libretas", SyncText.documents(3))
        assertEquals("12 GB disponibles", SyncText.freeSpace(12_400_000_000))
        assertEquals("850 MB disponibles", SyncText.freeSpace(850_000_000))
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

