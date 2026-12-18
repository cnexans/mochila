package dev.lienzo.app.sync

import dev.mochila.sync.SyncCapacitySummary
import dev.mochila.sync.SyncConsentState
import dev.mochila.sync.SyncDeviceSummary
import dev.mochila.sync.SyncPlatform
import dev.mochila.sync.SyncProposalState
import dev.mochila.sync.SyncRootKind
import dev.mochila.sync.SyncSelectionItem
import dev.mochila.sync.SyncServiceState
import dev.mochila.sync.WireUuid
import kotlin.math.ceil

/**
 * What «Mis dispositivos» says, as pure functions over the SyncService state (no Compose), so JVM tests pin the
 * wording. Spanish with vos, the register decided for Lienzo's sync strings (the prototypes in
 * docs/2026/12-15-sincronizacion-local/ui).
 */
object SyncText {
    /** Nouns that differ between Libreta and Lienzo. */
    const val DOCUMENTS = "tableros"
    const val FOLDER_DETAIL = "Tablero y subtableros"
    const val APP = "Lienzo"

    const val TITLE = "Mis dispositivos"
    const val PAIR = "Vincular dispositivo"
    const val ENABLE = "Activar sincronización local"
    const val DISABLE = "Desactivar sincronización"
    /** Apple's ConsentView words (ui/README.md «Textos comunes»: same words on both platforms). */
    const val CONSENT_BODY =
        "$APP puede sincronizar tu biblioteca con tus otros dispositivos en la misma red local o en el punto de acceso de tu teléfono. Sin cuentas ni nube."
    const val CONSENT_DETAIL = "Hasta que la actives, $APP no busca, anuncia ni recibe nada en la red."

    /** Pairing states, Apple's words: the code comparison and the wait for the other device's confirmation. */
    fun pairTitle(peerName: String?) = peerName?.let { "Vincular $it" } ?: PAIR

    /** A pairing that still needs this screen (a QR on show, a connection, a code or an approval to answer). */
    fun pairingInProgress(p: dev.mochila.sync.SyncPairingState) = when (p) {
        dev.mochila.sync.SyncPairingState.Idle, is dev.mochila.sync.SyncPairingState.Paired, is dev.mochila.sync.SyncPairingState.Failed -> false
        else -> true
    }

    /** The pairing screen's title per state, Apple's SyncScreen titles (ui/README.md «Textos comunes»). */
    fun pairingTitle(p: dev.mochila.sync.SyncPairingState, scanning: Boolean): String = when (p) {
        is dev.mochila.sync.SyncPairingState.ShowingQr -> SHOW_QR_TITLE
        dev.mochila.sync.SyncPairingState.Scanning -> SCAN_QR
        is dev.mochila.sync.SyncPairingState.ApprovingPeer -> "¿Vincular ${p.peerName}?"
        is dev.mochila.sync.SyncPairingState.ComparingCode -> pairTitle(p.peerName)
        is dev.mochila.sync.SyncPairingState.AwaitingPeer -> pairTitle(p.peerName)
        else -> if (scanning) SCAN_QR else PAIR
    }
    const val SHOW_QR_TITLE = "Escaneá este código"

    /** «iPad quiere vincularse…»; the platform is named only when the device's name does not already say it. */
    fun pairingRequest(peerName: String, platform: String) =
        (if (peerName.equals(platform, ignoreCase = true)) peerName else "$peerName ($platform)") +
            " quiere vincularse con este dispositivo. Aprobalo solo si es tuyo y lo tenés delante."

    /** Under the QR: a Mac has no camera, so a QR shown for a Mac is a dead end without this. */
    const val QR_FOR_MAC = "Si el otro dispositivo es una Mac, mostrá el código en la Mac o usá «Comparar código de verificación»."
    const val CODES_MATCH = "Comprobá que los códigos coincidan en ambos dispositivos."
    fun awaitingPeer(peerName: String) = "Esperando la confirmación en $peerName…"

    /** This device already approved the peer's proposal and waits for a round (Apple: the same title and notice). */
    fun selectionTitle(@Suppress("UNUSED_PARAMETER") p: SyncProposalState) = "Qué sincronizar"
    fun waitingRemoteNotice(peerName: String) = "Ya aprobaste esta selección. Se aplica al próximo encuentro con $peerName."
    fun approvedHereTitle(name: String) = "Aprobado · se aplica al próximo encuentro con $name"
    const val APPROVED_HERE_DETAIL = "Se aplica cuando ambas apps estén abiertas en la misma red."
    const val PAIR_BODY = "Abrí «$TITLE → $PAIR» en $APP en el otro dispositivo. Conectá ambos a la misma red o al punto de acceso de tu teléfono."

    /** Pairing words shared with Apple's SyncScreen (ui/README.md «Textos comunes»: same words on both platforms). */
    const val PAIRING_IS_SAFE = "Vincular no comparte archivos. Elegí el contenido en el siguiente paso."
    const val SHOW_QR = "Mostrar código QR"
    const val SCAN_QR = "Escanear código QR"
    const val COMPARE_CODE = "Comparar código de verificación"
    const val CODE_WINDOW = "Tenés dos minutos para confirmar."

    /** What TalkBack reads for the verification code: digit by digit («4 8 2 9 1 3»), as Apple's spaced-digit label. */
    fun spokenCode(code: dev.mochila.sync.SyncSasCode) = code.digits.toList().joinToString(" ")
    const val SCAN_HINT = "Escaneá el código con $APP en el otro dispositivo, desde «$PAIR → $SCAN_QR»."
    const val QR_REJECTED = "Ese código QR no es de $APP. Abrí «$PAIR» en $APP en el otro dispositivo."

    /** The direction headers of «Qué sincronizar» and of a peer's proposal (Apple: «Recibir de iPad» / «Enviar a iPad»). */
    fun receiveFrom(peerName: String) = "Recibir de $peerName"
    fun sendTo(peerName: String) = "Enviar a $peerName"
    const val NO_DEVICES = "Todavía no vinculaste ningún dispositivo."

    fun platform(p: SyncPlatform) = when (p) {
        SyncPlatform.MAC -> "Mac"
        SyncPlatform.IPAD -> "iPad"
        SyncPlatform.IPHONE -> "iPhone"
        SyncPlatform.ANDROID -> "Android"
        SyncPlatform.OTHER -> "Otro dispositivo"
    }

    /** «hace un momento», «hace 5 min», «hace 3 h», «hace 2 días», or «Nunca». */
    fun ago(atMillis: Long?, nowMillis: Long): String {
        if (atMillis == null) return "Sin encuentros todavía"
        val minutes = (nowMillis - atMillis).coerceAtLeast(0) / 60_000
        return when {
            minutes < 1 -> "hace un momento"
            minutes < 60 -> "hace $minutes min"
            minutes < 24 * 60 -> "hace ${minutes / 60} h"
            minutes < 48 * 60 -> "hace 1 día"
            else -> "hace ${minutes / (24 * 60)} días"
        }
    }

    /**
     * The line under a paired device in the drawer and the device list, as Apple's `SyncText.sidebarDetail` (ui/README.md
     * «Textos comunes»: same words on both platforms): «En la red local», «En pausa», «Sin conexión · hace 1 h».
     */
    fun sidebarDetail(d: SyncDeviceSummary, paused: Boolean, nowMillis: Long): String = when {
        d.status == SyncDeviceSummary.Status.Unreachable ->
            d.lastContactMillis?.let { "Sin conexión · " + ago(it, nowMillis) } ?: "Sin conexión"
        paused -> "En pausa"
        d.status is SyncDeviceSummary.Status.Error -> "Requiere atención"
        else -> "En la red local"
    }

    /** A device row in «Mis dispositivos»: «En la red local · 3 libretas» (Apple's devices list). */
    fun deviceRow(d: SyncDeviceSummary, paused: Boolean, nowMillis: Long) =
        sidebarDetail(d, paused, nowMillis) + " · " + documents(d.documents)

    /** The line under a device page's title, as Apple's `SyncText.statusDetail` with the app noun. */
    fun statusDetail(d: SyncDeviceSummary, nowMillis: Long): String = when (val s = d.status) {
        is SyncDeviceSummary.Status.Syncing -> "Mantené ambas apps abiertas."
        SyncDeviceSummary.Status.NoSelection -> "Elegí contenido para empezar."
        SyncDeviceSummary.Status.AwaitingApproval -> if (d.approvedHere) APPROVED_HERE_DETAIL else "Abrí la app en ${d.name} y aprobá la selección."
        is SyncDeviceSummary.Status.Pending ->
            if (s.documents == 1) "${documents(1)} espera el próximo encuentro." else "${documents(s.documents)} esperan el próximo encuentro."
        is SyncDeviceSummary.Status.Error -> s.error.message
        SyncDeviceSummary.Status.UpToDate, SyncDeviceSummary.Status.Unreachable -> lastContact(d, nowMillis)
    }

    /** The heading of a device's page (prototype «overview»). */
    fun headline(d: SyncDeviceSummary, paused: Boolean): String = when (d.status) {
        // An open «Revisar versiones» waits on this user: the pair is not current until they decide (Apple twin).
        SyncDeviceSummary.Status.UpToDate -> when {
            paused -> "Sincronización en pausa"
            d.synchronized.any { it.inReview } -> "Revisar versiones con ${d.name}"
            else -> "Al día con ${d.name}"
        }
        is SyncDeviceSummary.Status.Syncing -> "Sincronizando…"
        // As the prototype and Apple: pending changes win over the pause in the title.
        is SyncDeviceSummary.Status.Pending -> "Cambios pendientes"
        SyncDeviceSummary.Status.Unreachable -> "${d.name} está sin conexión"
        SyncDeviceSummary.Status.AwaitingApproval -> if (d.approvedHere) approvedHereTitle(d.name) else "Confirmar en ${d.name}"
        SyncDeviceSummary.Status.NoSelection -> "${d.name} vinculado"
        // Same as Apple's SyncText.statusTitle: only a type the app cannot read asks for an update.
        is SyncDeviceSummary.Status.Error ->
            if ((d.status as SyncDeviceSummary.Status.Error).error.code == dev.mochila.sync.SyncUserError.Code.UNSUPPORTED_TYPE) "Actualización necesaria" else "Revisá ${d.name}"
    }

    /** The row title of a selection item: a library root reads «Toda la biblioteca». */
    fun itemTitle(i: SyncSelectionItem): String = if (i.kind == SyncRootKind.LIBRARY) "Toda la biblioteca" else i.title

    /** «Vence en 1:59» while the pairing window is open. */
    fun expiry(remainingMillis: Long): String {
        if (remainingMillis <= 0) return "La vinculación venció. Volvé a empezar en ambos dispositivos."
        val s = ((remainingMillis + 999) / 1000).toInt()
        return "Vence en %d:%02d".format(s / 60, s % 60)
    }

    /** The «Confirmar en …» sentence, built from the granted roots (only a library root covers future content). */
    fun confirmScope(p: SyncProposalState): String {
        val items = p.incoming + p.outgoing
        val byId = items.associateBy { it.id }
        val roots = items.filter { s -> s.selected && generateSequence(s.parent) { byId[it]?.parent }.take(64).none { byId[it]?.selected == true } }
        val names = roots.joinToString(", ") {
            when (it.kind) {
                SyncRootKind.LIBRARY -> "Toda la biblioteca, incluido el contenido futuro"
                SyncRootKind.FOLDER -> "${it.title} (${FOLDER_DETAIL.lowercase()})"
                SyncRootKind.DOCUMENT -> it.title
            }
        }
        // A proposal the peer made is already approved there: no second approval to ask for.
        val then = if (p.approvedRemotely) "" else " Después, aprobá también en ${p.peerName}."
        return "$names. Los cambios se sincronizarán en ambos sentidos.$then Podés revocar el acceso en cualquiera de los dispositivos."
    }

    /**
     * Whether the draft grants anything the pair's active grant ([granted] roots) does not cover: an item neither
     * granted nor under a granted ancestor. Narrowing never expands.
     */
    fun expands(items: List<SyncSelectionItem>, granted: Set<WireUuid>): Boolean {
        val byId = items.associateBy { it.id }
        return items.any { item ->
            item.selected && item.id !in granted && generateSequence(item.parent) { byId[it]?.parent }.take(64).none { it in granted }
        }
    }

    /**
     * Whether saving needs «Revisar acceso» and its scope dialog: a peer's proposal always does (this screen approves
     * the exact selection), and so does anything beyond the active grant. A narrowing is saved at once (prototype
     * save(), RFC «Bilateral grants»).
     */
    fun needsReview(p: SyncProposalState, granted: Set<WireUuid>): Boolean =
        (p.approvedRemotely && !p.approvedLocally) || expands(p.incoming + p.outgoing, granted)

    const val NO_ACCESS = "Sin acceso a documentos"
    const val EMPTY_SCOPE = "Sin acceso a documentos. Las copias locales se conservan."
    /** «Guardar sin sincronizar» with nothing granted yet (a new pair): the other device may still wait for this one. */
    fun emptyScopeNewPair(name: String) = "No se sincroniza nada con $name. Si preferís elegir desde $name, tocá «Elegir desde este dispositivo» allí."
    const val COMPLETED = "Sincronización completada."

    /** «Contenido sincronizado» as the prototype names it: «Toda la biblioteca», the one folder, «Selección individual». */
    fun scopeName(roots: List<SyncSelectionItem>): String = when {
        roots.isEmpty() -> NO_ACCESS
        roots.any { it.kind == SyncRootKind.LIBRARY } -> "Toda la biblioteca"
        roots.size == 1 && roots[0].kind == SyncRootKind.FOLDER -> roots[0].title
        else -> "Selección individual"
    }

    /** «Sincronización completada.» when a round ends with the pair up to date. */
    fun completion(old: SyncDeviceSummary.Status, new: SyncDeviceSummary.Status): String? =
        if (old is SyncDeviceSummary.Status.Syncing && new == SyncDeviceSummary.Status.UpToDate) COMPLETED else null

    /** PRD «Existing libraries»: possible duplicates shown before approving (same words as Apple). */
    const val DUPLICATES_TITLE = "Posibles duplicados"
    const val DUPLICATES_INTRO = "Estos documentos tienen el mismo nombre en ambos dispositivos pero no comparten historial. Se mantienen separados salvo que los vincules."
    const val LINK = "Vincular"
    const val KEEP_SEPARATE = "Mantener separados"

    fun duplicate(c: dev.mochila.sync.SyncDuplicateCandidate, peerName: String) = "${c.localTitle}: en este dispositivo y en $peerName"

    fun duplicateOutcome(linked: Boolean) =
        if (linked) "Se tratarán como el mismo documento." else "Quedarán dos documentos independientes."

    /** «iPad propone sincronizar: …» above a peer's proposal. */
    fun proposalNotice(p: SyncProposalState): String {
        val names = confirmScope(p).substringBefore(". Los cambios")
        return "${p.peerName} propone sincronizar: $names. Revisá y aprobá la misma selección."
    }

    /** The waiting side after pairing (WIRE.md «Session engine» 3: one proposer per new pair). */
    fun awaitingTitle(peerName: String) = "Esperando a que $peerName elija qué sincronizar"

    fun awaitingDetail(peerName: String) =
        "Cuando $peerName elija, vas a ver acá exactamente qué se sincroniza y cuánto espacio ocupa, para aprobarlo o " +
            "rechazarlo. Mantené $APP abierta en ambos dispositivos."

    const val CHOOSE_HERE = "Elegir desde este dispositivo"

    /** The read-only approval of the peer's proposal. */
    fun approvalTitle(peerName: String) = "$peerName propone sincronizar"

    fun approvalDetail(peerName: String) =
        "Revisá lo que propone $peerName. Al aprobar, ambos dispositivos podrán editar, restaurar y eliminar lo " +
            "seleccionado y la sincronización empieza sola. Quitar el acceso conserva las copias locales."

    /** The scanner fallback; code pairing is offered only while it is enabled. */
    fun scannerUnavailable(codePairing: Boolean) =
        "Este dispositivo no puede escanear códigos QR. Mostrá el código QR en este dispositivo y escanealo desde el otro" +
            (if (codePairing) ", o usá «Comparar código de verificación»." else ".")

    fun percent(bytes: Long, of: Long): Int = if (of <= 0) 0 else ((bytes * 100) / of).toInt().coerceIn(0, 100)

    /** The app noun (ui/README.md: «2 tableros esperan…»), like Apple's documentNoun. */
    fun documents(n: Int) = if (n == 1) "1 tablero" else "$n tableros"

    /** «Último encuentro · hace 1 h» or «Sin encuentros todavía»: never claims every device is current. */
    fun lastContact(d: SyncDeviceSummary, nowMillis: Long) =
        d.lastContactMillis?.let { "Último encuentro · " + ago(it, nowMillis) } ?: "Sin encuentros todavía"

    /** One line about sync for the whole library (the «Dispositivos» tab badge and summaries). */
    fun footer(s: SyncServiceState): String = when {
        s.consent == SyncConsentState.OFF -> "Biblioteca local de este dispositivo\nSincronización desactivada · se comparte con .lienzo"
        s.consent == SyncConsentState.PERMISSION_DENIED -> "Biblioteca local de este dispositivo\nSin acceso a la red local · se comparte con .lienzo"
        // Apple's SyncFooter words (ui/README.md «Textos comunes»).
        s.devices.isEmpty() -> "Biblioteca local de este dispositivo\nVinculá un dispositivo para sincronizar"
        else -> "Biblioteca local de este dispositivo\nSincroniza con tus dispositivos en la red local"
    }

    /**
     * One device's space line (PRD «Before the first transfer»). «A descargar» rather than the prototype's «Descarga»,
     * which reads as a tú imperative (WordingTest).
     */
    fun capacity(c: SyncCapacitySummary): String =
        "${c.deviceName} · A descargar ${c.downloadMB} MB · Necesita ${c.peakMB} MB · " +
            (c.freeMB?.let { "Libres " + freeFigure(it) } ?: "Libres: se comprueba al conectar")

    /**
     * Free space on the capacity line: MB up to 9999, then GB with one decimal («Libres 20,5 GB»), rounded down, so the
     * line does not show five-digit MB next to the sidebar's «21 GB disponibles». Apple `SyncText.freeFigure`.
     */
    fun freeFigure(mb: Long): String =
        if (mb < 10_000) "$mb MB" else "${mb / 1_000},${(mb % 1_000) / 100} GB"

    /**
     * «Faltan 10 MB en iPad. Reducí la selección o liberá espacio.», Apple's words (ui/README.md «Textos comunes»):
     * both capacity lines show together, so the line names the device. On the read-only approval of [proposer]'s
     * selection this side cannot change it: it asks the proposer instead.
     */
    fun deficit(c: SyncCapacitySummary, proposer: String? = null): String? {
        if (c.deficitMB <= 0) return null
        val name = if (c.deviceName == THIS_DEVICE_NAME) "este dispositivo" else c.deviceName
        val missing = "Faltan ${c.deficitMB} MB en $name."
        return when {
            proposer == null -> "$missing Reducí la selección o liberá espacio."
            c.deviceName == proposer -> "$missing Pedí a $proposer que reduzca la selección o libere espacio."
            else -> "$missing Liberá espacio o pedí a $proposer que reduzca la selección."
        }
    }

    /** The controllers' name for the local capacity line. */
    private const val THIS_DEVICE_NAME = "Este dispositivo"

    const val TEMPORARY = "El espacio necesario incluye archivos temporales."

    /**
     * The approve button, as Apple's SelectionView: disabled «Sin espacio», «Guardar sin sincronizar» for an empty
     * selection, «Revisar acceso» when the scope dialog follows ([needsReview]), else «Guardar»: a narrowing of the
     * active grant ([granted] roots) takes effect at once, so the label promises no review.
     */
    fun approveLabel(p: SyncProposalState, granted: Set<WireUuid> = emptySet()): String = when {
        (p.local?.deficitMB ?: 0) > 0 || (p.remote?.deficitMB ?: 0) > 0 -> "Sin espacio"
        p.local == null || p.remote == null -> "Calculando espacio…"
        selectedCount(p) == 0 -> "Guardar sin sincronizar"
        needsReview(p, granted) -> "Revisar acceso"
        else -> "Guardar"
    }

    fun selectedCount(p: SyncProposalState) = (p.incoming + p.outgoing).count { it.selected }

    fun waitingRemote(p: SyncProposalState) = p.approvedLocally && !p.approvedRemotely

    fun itemDetail(i: SyncSelectionItem): String = when (i.kind) {
        SyncRootKind.LIBRARY -> "Incluye contenido nuevo"
        SyncRootKind.FOLDER -> FOLDER_DETAIL
        SyncRootKind.DOCUMENT -> megabytes(i.bytes)
    }

    /** Sizes as disclosed: decimal MB, rounded up (Apple `SyncText.documentMegabytes`: 1.5 MB reads «2 MB» on both). */
    fun megabytes(bytes: Long) = "${if (bytes <= 0) 0 else (bytes - 1) / 1_000_000 + 1} MB"

    /** Depth of each item under its parents in the list, for indentation. */
    fun depths(items: List<SyncSelectionItem>): Map<Any, Int> {
        val byId = items.associateBy { it.id }
        return items.associate { item ->
            var depth = 0
            var parent = item.parent
            while (parent != null && depth < 32) {
                depth++
                parent = byId[parent]?.parent
            }
            item.id to depth
        }
    }

    /** «Quedan 26 días» in the sync trash. */
    fun remaining(expiresAtMillis: Long, nowMillis: Long): String {
        val days = ceil((expiresAtMillis - nowMillis).coerceAtLeast(0) / 86_400_000.0).toInt()
        return if (days == 1) "Queda 1 día" else "Quedan $days días"
    }

    /** A board or reference card whose target the selection leaves out (PRD «First use»): never fetched silently. */
    const val OUT_OF_SELECTION = "Fuera de la selección"
    const val EXTEND_SELECTION = "Ampliá la selección en Dispositivos para recibirlo."
    /** The card action: opens «Dispositivos» on the pair that offers the target, with its selection open to edit. */
    const val EXTEND_SELECTION_ACTION = "Ampliar selección"
}
