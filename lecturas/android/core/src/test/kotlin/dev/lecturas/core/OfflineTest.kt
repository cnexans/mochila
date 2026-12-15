package dev.lecturas.core

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

class OfflineTest {
    @Test fun approvedSubjectFilter() {
        TempLibrary().use { t ->
            val file = File(dev.lecturas.core.conformance.LecturasConformance.root, "reader/files/esquema.pdf")
            val book = Importer.run(t.library, listOf(file), ImportOptions(minimumFreeBytes = 0)).first().book!!
            assertEquals(listOf(book.id), t.library.books(BookFilter(subjectHashes = setOf(book.sha256))).map { it.id })
            assertEquals(0, t.library.books(BookFilter(subjectHashes = emptySet())).size)
        }
    }

    @Test fun unsupervisedTopics() {
        val samples = mutableMapOf("empty" to "", "noise" to "unrelated story")
        repeat(4) {
            samples["a$it"] = "coral reefs and coral reefs"
            samples["b$it"] = "energía solar y energía solar"
        }
        val evidence = mutableMapOf<String, String>()
        val topics = LibraryTopics.discover(samples, evidence)
        assertEquals(setOf("Coral reefs", "Energía solar"), evidence.keys)
        assertEquals("Arrecifes de coral", spanishTopicNames["coral reefs"])
        assertEquals(8, topics.size)
        assertEquals("Coral reefs", topics["a0"])
        assertEquals("Energía solar", topics["b1"])
    }

    @Test fun compareTopicCounts() {
        val samples = listOf("coral reefs", "solar energy", "complex analysis", "machine learning")
            .flatMap { phrase -> (1..4).map { "$phrase$it" to "$phrase and $phrase" } }.toMap()
        val corpus = LibraryTopics.prepare(samples)
        assertEquals(5, corpus.recommended)
        val four = LibraryTopics.analyze(corpus, 4)
        assertEquals(4, four.values.toSet().size)
        assertEquals(16, four.size)
        val uncertain = mutableSetOf<String>()
        val two = LibraryTopics.analyze(corpus, 2, uncertain = uncertain)
        assertEquals(2, two.values.toSet().size)
        assertEquals(16, two.size)
        assertEquals(false, uncertain.isEmpty())
        assertEquals(four, LibraryTopics.analyze(corpus, 4))
    }

    @Test fun coldStart() {
        val text = "Álgebra lineal\nAutor: Laura Ruiz\nTrabajo práctico\nCalcular matrices y autovalores"
        val o = OfflineOrganization.predict(text, BookMetadata(), 5)
        assertEquals("guias-practicas", o.category)
        assertEquals("Álgebra lineal", o.title)
        assertEquals("Laura Ruiz", o.author)
        assertEquals("Álgebra lineal", o.tags.first())
        assertEquals(text, scanText(text, File("test"), 0) { _, _ -> error("unexpected OCR") })
        assertEquals(text, scanText("1", File("test"), 0) { _, _ -> text })
        assertEquals(null, OfflineOrganization.predict("", BookMetadata(), 1).category)
    }

    @Test fun consensus() {
        val examples = listOf("Geometría proyectiva I" to listOf("Geometría"),
            "Geometría proyectiva II" to listOf("Geometría", "Física"))
        assertEquals(listOf("Geometría"), TopicClusters.infer("Geometría proyectiva III", examples))
        assertEquals(emptyList<String>(), TopicClusters.infer("Literatura comparada", examples))
    }

    @Test fun subjectFromContent() {
        assertEquals("Informática", OfflineOrganization.subject("Machine learning and neural networks"))
        assertEquals("Juegos de rol", OfflineOrganization.subject("Saving throw and hit points"))
        assertEquals("Matemáticas", OfflineOrganization.subject("Álgebra lineal y espacios vectoriales"))
        assertEquals(null, OfflineOrganization.subject("Machine learning. Saving throw."))
    }
}

class SemanticGroupsTest {
    @Test fun signedVectorsAndDuplicates() {
        val data = SemanticGroups(mapOf("a" to doubleArrayOf(1.0, 0.0), "b" to doubleArrayOf(0.9, -0.1),
            "c" to doubleArrayOf(-1.0, 0.0), "d" to doubleArrayOf(-1.0, 0.1)))
        assertEquals(setOf("ab", "cd"), data.groups(2).map { it.sorted().joinToString("") }.toSet())
        assertEquals(1, SemanticGroups(mapOf("a" to doubleArrayOf(1.0), "b" to doubleArrayOf(1.0))).groups(4).size)
        assertEquals(0, SemanticGroups(emptyMap()).groups(4).size)
    }
}

class TopicPoolTest {
    @Test fun thresholdCoverageAndGranularity() {
        val types = mutableMapOf("x" to "guides", "y" to "notes")
        repeat(12) { types["b$it"] = "books"; types["p$it"] = "papers" }
        val pools = TopicPool.plan(types, "books")
        assertEquals(listOf(3, 4, 2), pools.map { it.recommended })
        assertEquals(setOf("x", "y"), pools.last().ids)
        assertEquals(types.keys.sorted(), pools.flatMap { it.ids }.sorted())
        assertEquals(1, TopicPool.plan(mapOf("x" to "books"), "books").single().recommended)
        assertEquals(0, TopicPool.plan(emptyMap(), "books").size)
    }
}

class Semantic17Test {
    @Test fun distributedAndIsolated() {
        val sample = SemanticTopics.sample("Título", "a".repeat(8000) + "b".repeat(2000))
        assertEquals(true, sample.contains("bbbb"))
        assertEquals(true, sample.toByteArray().size <= 1600)
        assertEquals((0..14 step 2).map { "$it" }, SemanticTopics.examples((0..14).map { "$it" }))
        val data = mapOf("a" to doubleArrayOf(1.0,0.0), "b" to doubleArrayOf(0.98,0.02),
            "c" to doubleArrayOf(0.0,1.0), "d" to doubleArrayOf(0.02,0.98), "e" to doubleArrayOf(-1.0,-1.0))
        val result = SemanticTopics.cluster(data, 3)
        assertEquals(setOf("ab","cd","e"), result.groups.map { it.sorted().joinToString("") }.toSet())
        assertEquals(setOf("e"), result.pending)
        assertEquals(3 / kotlin.math.sqrt(10.0), SemanticTopics.blend(data.getValue("a"), data.getValue("c"))[0], 1e-6)
    }
}
