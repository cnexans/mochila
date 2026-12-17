package dev.mochila.sync.peer

import kotlin.system.exitProcess

/** Compile-only skeleton until the session engine and transport land (owner: T4). */
fun main(@Suppress("UNUSED_PARAMETER") args: Array<String>) {
    System.err.println(
        """
        usage: peer serve --app <app> --port <n> --state <dir>
               peer connect --app <app> --endpoint <host:port> --pin <sha256> --state <dir>
        not implemented yet (T4)
        """.trimIndent(),
    )
    exitProcess(2)
}
