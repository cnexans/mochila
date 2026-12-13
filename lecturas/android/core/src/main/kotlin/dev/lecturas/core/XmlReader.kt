package dev.lecturas.core

import dev.lecturas.core.generated.HtmlEntitiesData
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction

/** A parsed XML node (Swift `XMLNode`). Comments and processing instructions are dropped; CDATA becomes text. */
sealed class XmlNode {
    class Element(val element: XmlElement) : XmlNode()
    class Text(val text: String) : XmlNode()
}

/** One element: qualified name as written, resolved namespace, attributes in source order (Swift `XMLElement`). */
class XmlElement(
    val name: String,
    val localName: String,
    val namespace: String?,
    val attributes: List<Attribute>,
    val children: MutableList<XmlNode> = ArrayList(),
) {
    class Attribute(
        /** As written («xlink:href»). */
        val name: String,
        val localName: String,
        /** Resolved namespace URI (null without prefix). */
        val namespace: String?,
        val value: String,
    )

    /** The value of the first attribute named `name` as written. */
    fun attribute(name: String): String? = attributes.firstOrNull { it.name == name }?.value

    /** The value of the attribute with this local name in `namespace` (null namespace = unprefixed). */
    fun attribute(local: String, namespace: String?): String? =
        attributes.firstOrNull { it.localName == local && it.namespace == namespace }?.value

    val elements: List<XmlElement> get() = children.mapNotNull { (it as? XmlNode.Element)?.element }

    fun elements(local: String, namespace: String? = null): List<XmlElement> =
        elements.filter { it.localName == local && (namespace == null || it.namespace == namespace) }

    fun first(local: String, namespace: String? = null): XmlElement? =
        elements.firstOrNull { it.localName == local && (namespace == null || it.namespace == namespace) }

    /** Every descendant element in document order (depth-first, iterative). */
    fun descendants(): List<XmlElement> {
        val out = ArrayList<XmlElement>()
        val stack = ArrayList<XmlElement>(elements.reversed())
        while (stack.isNotEmpty()) {
            val e = stack.removeAt(stack.size - 1)
            out.add(e)
            stack.addAll(e.elements.reversed())
        }
        return out
    }

    /** Concatenated text of every descendant text node, in document order (DOM `textContent`). */
    val textContent: String
        get() {
            val out = StringBuilder()
            val stack = ArrayList<XmlNode>(children.reversed())
            while (stack.isNotEmpty()) {
                when (val n = stack.removeAt(stack.size - 1)) {
                    is XmlNode.Text -> out.append(n.text)
                    is XmlNode.Element -> stack.addAll(n.element.children.reversed())
                }
            }
            return out.toString()
        }
}

/** UTF-8 decoding as Swift's `String(decoding:as: UTF8.self)`: each maximal ill-formed subpart becomes one U+FFFD. */
object Utf8 {
    fun decode(b: ByteArray, from: Int = 0, to: Int = b.size): String {
        // Fast path: ASCII.
        var ascii = true
        for (i in from until to) if (b[i] < 0) { ascii = false; break }
        if (ascii) return String(b, from, to - from, Charsets.ISO_8859_1)
        val out = StringBuilder(to - from)
        var needed = 0
        var seen = 0
        var cp = 0
        var lower = 0x80
        var upper = 0xBF
        var i = from
        while (i < to) {
            val x = b[i].toInt() and 0xFF
            if (needed == 0) {
                when (x) {
                    in 0x00..0x7F -> out.append(x.toChar())
                    in 0xC2..0xDF -> { needed = 1; cp = x and 0x1F }
                    in 0xE0..0xEF -> {
                        if (x == 0xE0) lower = 0xA0
                        if (x == 0xED) upper = 0x9F
                        needed = 2; cp = x and 0x0F
                    }
                    in 0xF0..0xF4 -> {
                        if (x == 0xF0) lower = 0x90
                        if (x == 0xF4) upper = 0x8F
                        needed = 3; cp = x and 0x07
                    }
                    else -> out.append('�')
                }
                i++
                continue
            }
            if (x < lower || x > upper) {
                needed = 0; seen = 0; cp = 0; lower = 0x80; upper = 0xBF
                out.append('�')
                continue // the byte is read again
            }
            lower = 0x80; upper = 0xBF
            cp = (cp shl 6) or (x and 0x3F)
            seen++
            i++
            if (seen == needed) {
                out.appendCodePoint(cp)
                needed = 0; seen = 0; cp = 0
            }
        }
        if (needed != 0) out.append('�')
        return out.toString()
    }
}

/**
 * A bounded, linear-time XML parser (Swift `XMLReader`, docs/SPEC.md «Security» XML): no DTD processing (a
 * `<!DOCTYPE>` is skipped, one with an internal subset is refused), only the five XML entities, numeric references and
 * the HTML5 named entity table; depth ≤ 256, ≤ 256 attributes per element, ≤ 16 MiB per document, ≤ 2 000 000 nodes.
 * UTF-8 (BOM skipped), UTF-16 with a BOM, and an XML declaration naming ISO-8859-1 / windows-1252 is honoured (as
 * Latin-1). Errors are `invalid` with a Spanish message.
 */
object XmlReader {
    const val MAX_BYTES = 16 shl 20
    const val MAX_DEPTH = 256
    const val MAX_ATTRIBUTES = 256
    const val MAX_NODES = 2_000_000
    const val XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"

    fun parse(data: ByteArray, what: String = "XML"): XmlElement {
        if (data.size > MAX_BYTES) throw Errors.invalid("$what: el documento supera 16 MiB")
        return Parser(utf8Bytes(data, what), what).document()
    }

    fun parse(text: String, what: String = "XML"): XmlElement = parse(text.toByteArray(Charsets.UTF_8), what)

    internal fun utf8Bytes(b: ByteArray, what: String): ByteArray {
        fun u(i: Int) = b[i].toInt() and 0xFF
        if (b.size >= 3 && u(0) == 0xEF && u(1) == 0xBB && u(2) == 0xBF) return b.copyOfRange(3, b.size)
        if (b.size >= 2 && ((u(0) == 0xFE && u(1) == 0xFF) || (u(0) == 0xFF && u(1) == 0xFE))) {
            val cs = if (u(0) == 0xFE) Charsets.UTF_16BE else Charsets.UTF_16LE
            val s = try {
                cs.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(b, 2, b.size - 2)).toString()
            } catch (e: CharacterCodingException) {
                throw Errors.invalid("$what: texto UTF-16 no válido")
            }
            return s.toByteArray(Charsets.UTF_8)
        }
        if (b.size > 5 && u(0) == 0x3C && u(1) == 0x3F) {
            var end = -1
            for (i in 0 until minOf(200, b.size)) if (u(i) == 0x3E) { end = i; break }
            if (end < 0) end = minOf(b.size, 200)
            val decl = Utf8.decode(b, 0, end).lowercase(java.util.Locale.ROOT)
            if (decl.contains("iso-8859-1") || decl.contains("latin1") || decl.contains("windows-1252") || decl.contains("cp1252")) {
                return String(b, Charsets.ISO_8859_1).toByteArray(Charsets.UTF_8)
            }
        }
        return b
    }

    /** Named entities: the five XML ones and the HTML5 table (without the «;»). */
    val entities: Map<String, String> by lazy {
        val d = HashMap<String, String>()
        for (row in HtmlEntitiesData.packed.split(';')) {
            if (row.isEmpty()) continue
            val eq = row.indexOf('=')
            if (eq < 0) continue
            val name = row.substring(0, eq)
            val value = StringBuilder()
            for (hex in row.substring(eq + 1).split(',')) {
                if (hex.isEmpty()) continue
                val v = hex.toLongOrNull(16) ?: continue
                if (v in 0..0x10FFFF && v !in 0xD800..0xDFFF) value.appendCodePoint(v.toInt())
            }
            d[name] = value.toString()
        }
        for ((k, v) in listOf("amp" to "&", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'")) d[k] = v
        d
    }

    /** Swift `UInt32(_:radix:)`: an optional sign and digits; nil for anything else or overflow. */
    internal fun parseUInt32(s: String, radix: Int): Long? {
        var t = s
        var negative = false
        if (t.startsWith("+")) t = t.substring(1) else if (t.startsWith("-")) { t = t.substring(1); negative = true }
        if (t.isEmpty() || !t.all { Character.digit(it, radix) >= 0 && it.code < 128 }) return null
        var v = 0L
        for (c in t) {
            v = v * radix + Character.digit(c, radix)
            if (v > 0xFFFF_FFFFL) return null
        }
        if (negative && v != 0L) return null
        return v
    }

    /** A Unicode scalar value (Swift `Unicode.Scalar(UInt32)`). */
    internal fun isScalar(v: Long): Boolean = v in 0..0x10FFFF && v !in 0xD800..0xDFFF

    private class Parser(val bytes: ByteArray, val what: String) {
        var i = 0
        var nodes = 0

        fun fail(message: String) = Errors.invalid("$what no válido: $message (byte $i)")

        fun u(k: Int) = bytes[k].toInt() and 0xFF

        fun peek(s: String): Boolean {
            if (i + s.length > bytes.size) return false
            for (k in s.indices) if (u(i + k) != s[k].code) return false
            return true
        }

        fun isSpace(b: Int) = b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D

        fun skipSpace() {
            while (i < bytes.size && isSpace(u(i))) i++
        }

        fun skipPast(terminator: String, thing: String) {
            val t = terminator
            while (i + t.length <= bytes.size) {
                if (u(i) == t[0].code) {
                    var ok = true
                    for (k in 1 until t.length) if (u(i + k) != t[k].code) { ok = false; break }
                    if (ok) { i += t.length; return }
                }
                i++
            }
            throw fail("$thing sin cerrar")
        }

        fun misc(allowDoctype: Boolean) {
            while (true) {
                skipSpace()
                if (peek("<?")) { skipPast("?>", "instrucción de procesamiento"); continue }
                if (peek("<!--")) { skipPast("-->", "comentario"); continue }
                if (peek("<!DOCTYPE") || peek("<!doctype")) {
                    if (!allowDoctype) throw fail("DOCTYPE fuera de lugar")
                    var quote = -1
                    while (i < bytes.size) {
                        val b = u(i)
                        if (quote >= 0) {
                            if (b == quote) quote = -1
                        } else if (b == 0x22 || b == 0x27) {
                            quote = b
                        } else if (b == 0x5B) {
                            throw Errors.invalid("$what no válido: DTD interna no permitida")
                        } else if (b == 0x3E) {
                            i++
                            break
                        }
                        i++
                    }
                    continue
                }
                return
            }
        }

        fun document(): XmlElement {
            misc(allowDoctype = true)
            if (i >= bytes.size || u(i) != 0x3C) throw fail("falta el elemento raíz")
            val root = element(1, listOf(mapOf("xml" to XML_NAMESPACE)))
            misc(allowDoctype = false)
            if (i < bytes.size) throw fail("contenido después del elemento raíz")
            return root
        }

        fun name(): String {
            val start = i
            while (i < bytes.size) {
                val b = u(i)
                if (isSpace(b) || b == 0x2F || b == 0x3E || b == 0x3D || b == 0x3C || b == 0x22 || b == 0x27) break
                i++
            }
            if (i <= start) throw fail("falta un nombre")
            return Utf8.decode(bytes, start, i)
        }

        private fun split(q: String): Pair<String?, String> {
            val c = q.indexOf(':')
            return if (c >= 0) q.substring(0, c) to q.substring(c + 1) else null to q
        }

        fun element(depth: Int, scopes: List<Map<String, String>>): XmlElement {
            if (depth > MAX_DEPTH) throw Errors.invalid("$what no válido: más de $MAX_DEPTH niveles")
            nodes++
            if (nodes > MAX_NODES) throw Errors.invalid("$what no válido: demasiados nodos")
            i++ // <
            val qname = name()
            val raw = ArrayList<Pair<String, String>>()
            var selfClosing = false
            while (true) {
                skipSpace()
                if (i >= bytes.size) throw fail("etiqueta <$qname> sin cerrar")
                if (u(i) == 0x3E) { i++; break }
                if (u(i) == 0x2F) {
                    if (i + 1 >= bytes.size || u(i + 1) != 0x3E) throw fail("«/» inesperado")
                    i += 2; selfClosing = true; break
                }
                val an = name()
                skipSpace()
                if (i >= bytes.size || u(i) != 0x3D) throw fail("atributo «$an» sin valor")
                i++
                skipSpace()
                if (i >= bytes.size || (u(i) != 0x22 && u(i) != 0x27)) throw fail("valor de «$an» sin comillas")
                val q = u(i)
                i++
                val start = i
                while (i < bytes.size && u(i) != q) {
                    if (u(i) == 0x3C) throw fail("«<» en el valor de «$an»")
                    i++
                }
                if (i >= bytes.size) throw fail("valor de «$an» sin cerrar")
                val value = decode(start, i, attribute = true)
                i++
                if (raw.any { it.first == an }) throw fail("atributo «$an» repetido")
                raw.add(an to value)
                if (raw.size > MAX_ATTRIBUTES) throw Errors.invalid("$what no válido: más de $MAX_ATTRIBUTES atributos en <$qname>")
            }
            val scope = HashMap(scopes.lastOrNull() ?: emptyMap())
            var declared = false
            for ((n, v) in raw) {
                if (n == "xmlns") { scope[""] = v; declared = true } else if (n.startsWith("xmlns:")) { scope[n.substring(6)] = v; declared = true }
            }
            val newScopes = if (declared) scopes + listOf(scope) else scopes
            val (prefix, local) = split(qname)
            val ns = if (prefix != null) scope[prefix] else scope[""]
            val attributes = ArrayList<XmlElement.Attribute>()
            for ((n, v) in raw) {
                if (n == "xmlns" || n.startsWith("xmlns:")) continue
                val (ap, al) = split(n)
                attributes.add(XmlElement.Attribute(n, al, ap?.let { scope[it] }, v))
            }
            val el = XmlElement(qname, local, ns, attributes)
            if (selfClosing) return el
            var textStart = -1
            var textEnd = -1
            // Text is accumulated as byte ranges (it may be interrupted by comments and PIs).
            val text = java.io.ByteArrayOutputStream()
            fun flush() {
                if (text.size() == 0) return
                nodes++
                if (nodes > MAX_NODES) throw Errors.invalid("$what no válido: demasiados nodos")
                val b = text.toByteArray()
                el.children.add(XmlNode.Text(decodeBytes(b, 0, b.size, attribute = false)))
                text.reset()
            }
            while (true) {
                if (i >= bytes.size) throw fail("<$qname> sin cerrar")
                val b = u(i)
                if (b == 0x3C) {
                    if (textStart >= 0) { text.write(bytes, textStart, textEnd - textStart); textStart = -1 }
                    if (peek("</")) {
                        flush()
                        i += 2
                        val end = name()
                        skipSpace()
                        if (i >= bytes.size || u(i) != 0x3E) throw fail("cierre </$end> mal formado")
                        i++
                        if (end != qname) throw fail("se esperaba </$qname> y vino </$end>")
                        return el
                    }
                    if (peek("<!--")) { skipPast("-->", "comentario"); continue }
                    if (peek("<![CDATA[")) {
                        i += 9
                        val start = i
                        skipPast("]]>", "CDATA")
                        flush()
                        nodes++
                        el.children.add(XmlNode.Text(Utf8.decode(bytes, start, i - 3)))
                        continue
                    }
                    if (peek("<?")) { skipPast("?>", "instrucción de procesamiento"); continue }
                    if (peek("<!")) throw fail("declaración no permitida")
                    flush()
                    val child = element(depth + 1, newScopes)
                    el.children.add(XmlNode.Element(child))
                    continue
                }
                if (textStart < 0) textStart = i
                i++
                textEnd = i
            }
        }

        fun decode(from: Int, to: Int, attribute: Boolean): String = decodeBytes(bytes, from, to, attribute)

        /** Text with references decoded; attribute values normalize tabs and line breaks to spaces. */
        fun decodeBytes(s: ByteArray, from: Int, to: Int, attribute: Boolean): String {
            var hasAmp = false
            var hasCR = false
            var hasWs = false
            for (k in from until to) {
                when (s[k].toInt()) {
                    0x26 -> hasAmp = true
                    0x0D -> { hasCR = true; hasWs = true }
                    0x09, 0x0A -> hasWs = true
                }
            }
            if (!hasAmp && !(attribute && hasWs) && !hasCR) return Utf8.decode(s, from, to)
            val out = java.io.ByteArrayOutputStream(to - from)
            var k = from
            while (k < to) {
                val b = s[k].toInt() and 0xFF
                if (b == 0x26) {
                    var semi = -1
                    for (j in k until minOf(to, k + 40)) if (s[j].toInt() == 0x3B) { semi = j; break }
                    if (semi < 0) throw fail("«&» sin «;»")
                    val ref = Utf8.decode(s, k + 1, semi)
                    if (ref.startsWith("#")) {
                        val hex = ref.startsWith("#x") || ref.startsWith("#X")
                        val v = parseUInt32(ref.substring(if (hex) 2 else 1), if (hex) 16 else 10)
                        if (v == null || v == 0L || !isScalar(v)) throw fail("referencia «&$ref;» no válida")
                        out.write(String(Character.toChars(v.toInt())).toByteArray(Charsets.UTF_8))
                    } else {
                        val v = entities[ref] ?: throw fail("entidad «&$ref;» desconocida")
                        out.write(v.toByteArray(Charsets.UTF_8))
                    }
                    k = semi + 1
                    continue
                }
                if (b == 0x0D) {
                    out.write(if (attribute) 0x20 else 0x0A)
                    if (k + 1 < to && s[k + 1].toInt() == 0x0A) k++
                } else if (attribute && (b == 0x09 || b == 0x0A)) {
                    out.write(0x20)
                } else {
                    out.write(b)
                }
                k++
            }
            val o = out.toByteArray()
            return Utf8.decode(o, 0, o.size)
        }
    }
}
