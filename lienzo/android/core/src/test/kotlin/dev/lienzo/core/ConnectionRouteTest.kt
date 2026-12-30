package dev.lienzo.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the forms look like (the exact numbers are pinned by `conformance/pure/connections.json`). */
class ConnectionRouteTest {
    private val from = Rect(0.0, 0.0, 200.0, 100.0)
    private val to = Rect(500.0, 300.0, 200.0, 100.0)

    private fun route(preset: ConnectionPreset, a: Rect = from, b: Rect = to) =
        ConnectionRoute.between(a, b, preset.shape, ConnectionRoute.presetPoints(preset, a, b))!!

    /** Signs of the turns along the line (consecutive equal ones merged): one = C/U/L, two = S/Z. */
    private fun turns(r: ConnectionRoute): Int {
        val signs = mutableListOf<Int>()
        for (i in 1 until r.line.size - 1) {
            val (a, b, c) = r.line.subList(i - 1, i + 2)
            val cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            val s = if (cross > 1e-6) 1 else if (cross < -1e-6) -1 else 0
            if (s != 0 && signs.lastOrNull() != s) signs.add(s)
        }
        return signs.size
    }

    @Test
    fun formsBendAsTheirLetters() {
        assertEquals(0, turns(route(ConnectionPreset.STRAIGHT)))
        for (p in listOf(ConnectionPreset.CURVE_C, ConnectionPreset.CURVE_U, ConnectionPreset.ELBOW_L, ConnectionPreset.ELBOW_U)) assertEquals(p.raw, 1, turns(route(p)))
        for (p in listOf(ConnectionPreset.CURVE_S, ConnectionPreset.ELBOW_Z)) assertEquals(p.raw, 2, turns(route(p)))
    }

    @Test
    fun linesAreContinuousAndSmooth() {
        for (p in ConnectionPreset.entries) {
            val r = route(p)
            assertEquals(r.vertices.size + 1, r.pieces.size)
            for (i in 1 until r.pieces.size) assertEquals(p.raw, r.pieces[i - 1].last(), r.pieces[i].first())
            // No sharp corner: consecutive segments never turn more than 30 degrees.
            for (i in 1 until r.line.size - 1) {
                val (a, b, c) = r.line.subList(i - 1, i + 2)
                val l = Math.hypot(b.x - a.x, b.y - a.y) * Math.hypot(c.x - b.x, c.y - b.y)
                if (l > 1e-9) assertTrue(p.raw, ((b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y)) / l > 0.86)
            }
        }
    }

    @Test
    fun aCurvePassesThroughItsBendPointAndFollowsTheCards() {
        val (shape, points) = ConnectionRoute.between(from, to, ConnectionShape.STRAIGHT)!!.dragging(ConnectionRoute.Handle.Kind.STRETCH, 0, 300.0, 50.0, 8.0)
        assertEquals(ConnectionShape.CURVED, shape)
        val r = ConnectionRoute.between(from, to, shape, points)!!
        assertEquals(ConnectionPoint(300.0, 50.0), r.vertices.single())
        assertEquals(0.0, r.distance(300.0, 50.0), 1e-9)
        val moved = ConnectionRoute.between(from.copy(x = 1000.0), to.copy(x = 1500.0), shape, points)!!
        assertEquals(ConnectionPoint(1300.0, 50.0), moved.vertices.single())
    }

    @Test
    fun draggingTheMiddleOfAZKeepsItSquareAndRemovingBendsStraightensIt() {
        val z = route(ConnectionPreset.ELBOW_Z)
        val (shape, points) = z.dragging(ConnectionRoute.Handle.Kind.STRETCH, 1, 300.0, 999.0, 8.0)
        val r = ConnectionRoute.between(from, to, shape, points)!!
        assertEquals(listOf(ConnectionPoint(300.0, 50.0), ConnectionPoint(300.0, 350.0)), r.vertices)
        val (one, rest) = r.removingVertex(0)
        assertEquals(ConnectionShape.ELBOW, one)
        val (none, empty) = ConnectionRoute.between(from, to, one, rest)!!.removingVertex(0)
        assertEquals(ConnectionShape.STRAIGHT, none)
        assertNull(empty)
    }

    @Test
    fun overlappingCardsDrawOnlyWithBendPoints() {
        val over = Rect(40.0, 20.0, 200.0, 100.0)
        for (s in ConnectionShape.entries) assertNull(ConnectionRoute.between(from, over, s))
        assertNotNull(ConnectionRoute.between(from, over, ConnectionShape.CURVED, listOf(ConnectionPoint(0.0, 300.0))))
    }

    @Test
    fun aVersionTwoLibraryKeepsItsArrows() {
        val home = java.nio.file.Files.createTempDirectory("lienzo-v2").toFile()
        try {
            val id = LienzoStore(home).let { s ->
                val c = s.write(Actor.USER) {
                    val b = it.createBoard("A").board
                    val x = it.addNote(b.id, "x", placement = Placement.At(0.0, 0.0))
                    val y = it.addNote(b.id, "y", placement = Placement.At(600.0, 0.0))
                    it.connect(x.id, y.id, label = "causa")
                }.value
                // Back to schema 2: the columns (and the v4 folders) did not exist.
                s.db.exec("DROP TABLE folders")
                s.db.exec("DROP INDEX boards_folder")
                s.db.exec("ALTER TABLE boards DROP COLUMN folder_id")
                s.db.exec("ALTER TABLE connections DROP COLUMN shape")
                s.db.exec("ALTER TABLE connections DROP COLUMN points")
                s.db.exec("PRAGMA user_version = 2")
                s.close()
                c.id
            }
            val s = LienzoStore(home)
            assertEquals(LienzoVersion.SCHEMA, s.db.scalarInt("PRAGMA user_version"))
            val c = s.connection(id)!!
            assertEquals("causa", c.label)
            assertNull(c.shape)
            assertNull(c.points)
            s.close()
        } finally {
            home.deleteRecursively()
        }
    }
}
