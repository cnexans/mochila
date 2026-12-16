package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class AdmissionTest {
    private fun strings(value: SyncJson?) = value!!.items!!.map { it.str!! }

    /**
     * Every session and plan of the shared corpus gets the expected outcome; plans are judged independently, so one
     * unsupported record blocks only its own plan, and an upgrade admits a previously rejected plan.
     */
    @Test
    fun corpusSessionsAndPlans() {
        val outcomes = HashSet<String>()
        for (session in Corpus.json("admission/cases.json")["sessions"]!!.items!!) {
            val name = session["name"]!!.str!!
            val app = session["app"]!!.str!!
            val admission = try {
                SyncTypeAdmission(app, strings(session["local"]), strings(session["remote"]))
            } catch (e: SyncTypeListException) {
                assertEquals(name, session["error"]!!["code"]!!.str, e.code.id)
                assertEquals(name, session["error"]!!["path"]!!.str, e.path)
                assertEquals(name, SyncErrorCode.INCOMPATIBLE, e.errorCode)
                outcomes += "session:${e.code.id}"
                continue
            }
            assertEquals("$name: expected a negotiation failure", SyncJson.Null, session["error"])
            assertEquals(name, strings(session["common"]), admission.common)
            for (plan in session["plans"]!!.items!!) {
                val label = "$name/${plan["name"]!!.str}"
                val direction = SyncPlanDirection.entries.first { it.wire == plan["direction"]!!.str }
                val required = strings(plan["requiredTypes"])
                val before = admission.checkPlan(required, direction)
                var result = before
                plan["manifest"]!!.str?.let { file ->
                    val manifest = SyncManifestCodec.decode(Corpus.bytes("manifests/valid/$file"), SyncProtocolId(app = app))
                    result = admission.checkManifest(required, manifest, direction)
                    if (before != null) assertEquals("$label: the declared check runs first", before, result)
                }
                val expect = plan["expect"]!!
                if (expect == SyncJson.Null) {
                    assertNull(label, result)
                    outcomes += "admitted"
                } else {
                    assertEquals(label, expect["reason"]!!.str, result?.reason?.id)
                    assertEquals(label, expect["type"]!!.str, result?.type)
                    assertEquals(label, SyncErrorCode.UNSUPPORTED_TYPE, result?.errorCode)
                    result?.let { outcomes += it.reason.id }
                    if (result?.reason == SyncTypeRejection.Reason.UNDECLARED || result?.reason == SyncTypeRejection.Reason.OVERDECLARED) {
                        assertNull("$label: misdeclaration is only visible in the records", before)
                    }
                }
            }
        }
        val every = SyncTypeRejection.Reason.entries.map { it.id }.toSet() + setOf("admitted", "session:cross_app")
        assertEquals("the corpus exercises every outcome", every, outcomes)
    }

    @Test
    fun namespaceIsTheWholeFirstLabel() {
        assertTrue(SyncTypeAdmission.belongs("libreta.page.v1", "libreta"))
        assertFalse(SyncTypeAdmission.belongs("libretas.page.v1", "libreta"))
        assertFalse(SyncTypeAdmission.belongs("lib.page.v1", "libreta"))
        assertFalse(SyncTypeAdmission.belongs("libreta", "libreta"))
        assertFalse(SyncTypeAdmission.belongs("lienzo.note.v1", "libreta"))
    }

    /** The app allowlists in the repository are inside their own namespace, so a HELLO built from them is accepted. */
    @Test
    fun appAllowlistsAdmitThemselves() {
        val repo = Corpus.root.canonicalFile.parentFile.parentFile
        for (app in listOf("libreta", "lienzo")) {
            val ids = repo.resolve("$app/conformance/sync-types.txt").readLines().filter { it.isNotEmpty() }
            assertTrue(app, ids.isNotEmpty())
            val admission = SyncTypeAdmission(app, ids, ids)
            assertNull(app, admission.checkPlan(admission.common, SyncPlanDirection.INCOMING))
            val other = if (app == "libreta") "lienzo" else "libreta"
            try {
                SyncTypeAdmission(other, emptyList(), ids)
                fail("$app: cross-app HELLO accepted")
            } catch (_: SyncTypeListException) {
            }
        }
    }
}
