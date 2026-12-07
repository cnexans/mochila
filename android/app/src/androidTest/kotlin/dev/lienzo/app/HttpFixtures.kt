package dev.lienzo.app

import android.content.res.AssetManager
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.FixtureTransport
import dev.lienzo.core.HttpRequest
import dev.lienzo.core.HttpResponse
import dev.lienzo.core.HttpTransport
import dev.lienzo.core.HttpTransportException
import dev.lienzo.core.LinkPreviewer
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The recorded HTTP exchanges of the conformance corpus (`conformance/http/<case>/`, packaged as test assets), so
 * link previews run on the emulator exactly as they do against the real sites, without any network.
 */
object HttpFixtures {
    private val root: File by lazy {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val dir = File(instrumentation.targetContext.cacheDir, "http-fixtures").apply { deleteRecursively() }
        copy(instrumentation.context.assets, "http", dir)
        dir
    }

    private fun copy(assets: AssetManager, path: String, to: File) {
        val children = assets.list(path).orEmpty()
        if (children.isEmpty()) {
            to.parentFile?.mkdirs()
            assets.open(path).use { input -> to.outputStream().use { input.copyTo(it) } }
        } else {
            for (c in children) copy(assets, "$path/$c", File(to, c))
        }
    }

    fun directory(case: String): File = File(root, case).also { require(File(it, "exchanges.json").isFile) { "no HTTP fixture $case" } }

    /** Several fixture directories as one transport (the first that has the URL answers). */
    fun transport(vararg cases: String): HttpTransport = MultiFixtureTransport(cases.map { FixtureTransport(directory(it)) })

    fun previewer(vararg cases: String): LinkPreviewer = LinkPreviewer(transport = transport(*cases))
}

/** Answers each request from the first fixture directory that recorded its URL; none → a network error. */
class MultiFixtureTransport(private val fixtures: List<FixtureTransport>) : HttpTransport {
    override fun send(request: HttpRequest): HttpResponse {
        val match = fixtures.firstOrNull { f -> f.exchanges.any { it.url == request.url } }
            ?: throw HttpTransportException("no fixture for ${request.url}")
        return match.send(request)
    }
}

/** Holds every request back until [open] (a slow network), to see the placeholder card and undo before the preview. */
class GatedTransport(private val base: HttpTransport) : HttpTransport {
    private val gate = CountDownLatch(1)

    @Volatile
    var requests = 0
        private set

    fun open() = gate.countDown()

    override fun send(request: HttpRequest): HttpResponse {
        requests++
        if (!gate.await(60, TimeUnit.SECONDS)) throw HttpTransportException("gate never opened")
        return base.send(request)
    }
}
