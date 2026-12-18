package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class RevisionGraphTest {
    companion object {
        /** Corpus labels: see graph/scenarios.json. */
        fun rev(label: String): WireUuid {
            val h = Sha256Hex.digest("rev:$label".toByteArray(Charsets.UTF_8)).value
            return WireUuid("${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}")
        }

        fun digest(label: String) = Sha256Hex.digest("manifest:$label".toByteArray(Charsets.UTF_8))
    }

    private fun head(value: SyncJson?): SyncRevisionRef {
        value!!.str?.let { return SyncRevisionRef(rev(it), digest(it)) }
        val pair = value.items!!.map { it.str!! }
        return SyncRevisionRef(rev(pair[0]), digest(pair[1]))
    }

    private fun records(scenario: SyncJson): List<SyncRevisionRecord> {
        val out = ArrayList<SyncRevisionRecord>()
        for (item in scenario["records"]!!.items!!) {
            val parts = item.items!!
            val label = parts[0].str!!
            val parents = parts[1].items!!.map { rev(it.str!!) }
            out += SyncRevisionRecord(rev(label), parents, digest(if (parts.size > 2) parts[2].str!! else label))
        }
        for (chain in scenario["chains"]?.items.orEmpty()) {
            val prefix = chain["prefix"]!!.str!!
            var previous = chain["parent"]!!.str
            for (k in 1..chain["count"]!!.long!!.toInt()) {
                val label = "$prefix$k"
                out += SyncRevisionRecord(rev(label), listOfNotNull(previous?.let(::rev)), digest(label))
                previous = label
            }
        }
        return out
    }

    private fun expected(value: SyncJson): SyncRevisionRelation {
        val reason = value["reason"]?.str
        return when (val relation = value["relation"]!!.str!!) {
            "same" -> SyncRevisionRelation.Same
            "ancestor" -> SyncRevisionRelation.Ancestor
            "descendant" -> SyncRevisionRelation.Descendant
            "divergent" -> SyncRevisionRelation.Divergent(rev(value["base"]!!.str!!))
            "unknown_base" -> SyncRevisionRelation.UnknownBase(SyncRevisionRelation.UnknownBase.Reason.entries.first { it.id == reason })
            "abort" -> SyncRevisionRelation.Abort(SyncRevisionRelation.Abort.Reason.entries.first { it.id == reason })
            "needs_history" -> SyncRevisionRelation.NeedsHistory(value["missing"]!!.items!!.map { rev(it.str!!) }.sorted())
            else -> error("unknown relation $relation")
        }
    }

    /** Every scenario classifies as expected, and the corpus covers every relation and reason. */
    @Test
    fun corpusScenarios() {
        val doc = Corpus.json("graph/scenarios.json")
        assertEquals(SyncRevisionGraph.MAX_REVISIONS_PER_ROUND.toLong(), doc["budget"]!!.long)
        val seen = HashSet<String>()
        for (scenario in doc["scenarios"]!!.items!!) {
            val name = scenario["name"]!!.str!!
            val result = SyncRevisionGraph.classify(head(scenario["local"]), head(scenario["remote"]), records(scenario))
            assertEquals(name, expected(scenario["expect"]!!), result)
            val expect = scenario["expect"]!!
            seen += listOfNotNull(expect["relation"]!!.str, expect["reason"]?.str).joinToString(":")
        }
        val every = setOf("same", "ancestor", "descendant", "divergent", "needs_history") +
            SyncRevisionRelation.UnknownBase.Reason.entries.map { "unknown_base:${it.id}" } +
            SyncRevisionRelation.Abort.Reason.entries.map { "abort:${it.id}" }
        assertEquals(every, seen)
    }

    /** Record order never changes the answer (shuffled with a fixed seed). */
    @Test
    fun recordOrderDoesNotMatter() {
        val random = java.util.Random(42)
        for (scenario in Corpus.json("graph/scenarios.json")["scenarios"]!!.items!!) {
            if (scenario["chains"] != null) continue
            val name = scenario["name"]!!.str!!
            val local = head(scenario["local"])
            val remote = head(scenario["remote"])
            val recs = records(scenario)
            val base = SyncRevisionGraph.classify(local, remote, recs)
            repeat(5) { assertEquals(name, base, SyncRevisionGraph.classify(local, remote, recs.shuffled(random))) }
        }
    }

    @Test
    fun labelDerivation() {
        assertNotEquals(rev("r1"), rev("r2"))
    }
}
