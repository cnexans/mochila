package dev.lecturas.app

import dev.lecturas.core.SemanticGroups
import dev.lecturas.core.Category
import dev.lecturas.core.TopicPool
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

/** Private beta. All blocking work runs on Dispatchers.IO. */
internal class SemanticService(private val cache: File) {
    private val credential = File(cache, "semantic-device.key")
    val available get() = BuildConfig.BUILD_TYPE == "beta" && credential.isFile
    private val examples = mutableMapOf<String, String>()
    private var embeddings = emptyMap<String, DoubleArray>()

    class Failure(message: String) : Exception(message)

    private suspend fun post(route: String, body: JSONObject): JSONObject {
        currentCoroutineContext().ensureActive()
        check(available)
        val connection = URL("https://api.mochila.page/api/v1/$route").openConnection() as HttpsURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15000
            connection.readTimeout = 55000
            connection.useCaches = false
            connection.requestMethod = "POST"
            connection.doOutput = true
            connection.setRequestProperty("Authorization", "Bearer " + credential.readText().trim())
            connection.setRequestProperty("Content-Type", "application/json")
            connection.outputStream.use { it.write(body.toString().toByteArray()) }
            when (connection.responseCode) {
                401 -> throw Failure("La credencial de la beta no está habilitada.")
                429 -> throw Failure("Se alcanzó el límite temporal. Volvé a intentarlo más tarde.")
                200 -> return connection.inputStream.bufferedReader().use { JSONObject(it.readText()) }
                else -> throw Failure("El servicio no está disponible. Probá más tarde o usá el modo sin conexión.")
            }
        } finally { connection.disconnect() }
    }

    private fun vector(row: JSONArray): DoubleArray {
        require(row.length() == 512)
        return DoubleArray(512) { row.getDouble(it).also { value -> require(value.isFinite()) } }
            .also { require(it.any { v -> v != 0.0 }) }
    }

    private fun String.limit(bytes: Int): String {
        val data = toByteArray()
        return String(data, 0, minOf(bytes, data.size), Charsets.UTF_8)
    }

    suspend fun prepare(samples: Map<String, String>) {
        val dir = File(cache, "embedding-small-512-v1").apply { mkdirs() }
        val vectors = mutableMapOf<String, DoubleArray>()
        data class Pending(val id: String, val text: String, val file: File)
        val pending = mutableListOf<Pending>()
        val whitespace = Regex("\\s+")
        for ((id, sample) in samples) {
            currentCoroutineContext().ensureActive()
            val text = sample.trim().replace(whitespace, " ").limit(1596)
            if (text.isBlank()) continue
            examples[id] = text.limit(220)
            val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray())
            val file = File(dir, digest.joinToString("") { "%02x".format(it) })
            val cached = if (file.isFile) runCatching { vector(JSONArray(file.readText())) }.getOrNull() else null
            if (cached != null) vectors[id] = cached else pending.add(Pending(id, text, file))
        }
        for (batch in pending.chunked(12)) {
            val result = post("embeddings", JSONObject().put("texts", JSONArray(batch.map { it.text }))).getJSONArray("vectors")
            require(result.length() == batch.size)
            batch.forEachIndexed { index, item ->
                val row = result.getJSONArray(index)
                vectors[item.id] = vector(row)
                runCatching { item.file.writeText(row.toString()) }
            }
        }
        embeddings = vectors
    }

    suspend fun analyze(count: Int, pool: TopicPool): Map<String, String> {
        val context = currentCoroutineContext()
        val groups = SemanticGroups(embeddings.filterKeys { it in pool.ids }).groups(count) { context.ensureActive() }
        if (groups.isEmpty()) throw Failure("No hay documentos para analizar.")
        val input = JSONArray(groups.map { it.take(4).map(examples::getValue) })
        val profile = when (Category.builtins.firstOrNull { it.id == pool.type }?.slug) {
            "papers" -> "papers"
            "guias-practicas" -> "guides"
            else -> if (pool.type == Category.defaultId) "books" else "general"
        }
        val names = post("categories", JSONObject().put("groups", input).put("profile", profile)).getJSONArray("names")
        require(names.length() == groups.size)
        return buildMap {
            groups.forEachIndexed { i, ids ->
                val name = names.getString(i).trim()
                require(name.isNotBlank())
                ids.forEach { put(it, name) }
            }
        }
    }
}
