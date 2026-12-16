package dev.mochila.sync

/** Which peer offers a plan. The sender must have advertised every required type and the receiver must support it. */
enum class SyncPlanDirection(override val wire: String) : WireEnum {
    /** The peer offers the plan and this device would apply it. */
    INCOMING("incoming"),

    /** This device offers the plan to the peer. */
    OUTGOING("outgoing"),
}

/**
 * HELLO type lists that cannot belong to one session: an ID outside the session app. Ends negotiation with
 * INCOMPATIBLE. [path] is `local[i]` or `remote[i]`.
 */
class SyncTypeListException(val code: Code, val path: String) : Exception("${code.id} at $path") {
    enum class Code(val id: String) { CROSS_APP("cross_app") }

    val errorCode: SyncErrorCode get() = SyncErrorCode.INCOMPATIBLE
}

/**
 * Why one plan is not admitted. Always reported as `ERROR(UNSUPPORTED_TYPE, plan)`; the plan's document keeps its prior
 * state and other plans continue (RFC «Mandatory type allowlist»). [type] is public vocabulary, safe to log.
 */
data class SyncTypeRejection(val reason: Reason, val type: String) {
    enum class Reason(val id: String) {
        /** The type belongs to another app's namespace. */
        CROSS_APP("cross_app"),

        /** The sending peer never advertised the type: a false capability claim. */
        UNADVERTISED("unadvertised"),

        /** The receiving peer does not support the type (unknown, future version or not implemented). */
        UNSUPPORTED("unsupported"),

        /** A validated record uses a type missing from `requiredTypes`. */
        UNDECLARED("undeclared"),

        /** `requiredTypes` lists a type no record uses. */
        OVERDECLARED("overdeclared"),
    }

    val errorCode: SyncErrorCode get() = SyncErrorCode.UNSUPPORTED_TYPE

    override fun toString() = "${reason.id} $type"
}

/**
 * Type admission for one session (RFC «Mandatory type allowlist»). Built from both HELLO `types` lists; decides per
 * plan, first from the declared `requiredTypes` before any object is requested, then again from the validated manifest
 * records before anything is applied. Must stay in step with TypeAdmission.swift.
 */
class SyncTypeAdmission(val app: String, val local: List<String>, val remote: List<String>) {
    private val localSet = local.toSet()
    private val remoteSet = remote.toSet()

    init {
        for ((side, list) in listOf("local" to local, "remote" to remote)) {
            val i = list.indexOfFirst { !belongs(it, app) }
            if (i >= 0) throw SyncTypeListException(SyncTypeListException.Code.CROSS_APP, "$side[$i]")
        }
    }

    /** Types both peers advertised, ascending by UTF-8 bytes. Only these can appear in an admitted plan. */
    val common: List<String>
        get() = local.filter { it in remoteSet }.sortedWith { a, b -> if (a == b) 0 else if (SyncWire.precedes(a, b)) -1 else 1 }

    /**
     * The check before requesting objects: each declared type, in order, must be in the session app, advertised by the
     * sender and supported by the receiver. Returns null when admitted.
     */
    fun checkPlan(requiredTypes: List<String>, direction: SyncPlanDirection): SyncTypeRejection? {
        val (sender, receiver) = when (direction) {
            SyncPlanDirection.INCOMING -> remoteSet to localSet
            SyncPlanDirection.OUTGOING -> localSet to remoteSet
        }
        for (type in requiredTypes) {
            if (!belongs(type, app)) return SyncTypeRejection(SyncTypeRejection.Reason.CROSS_APP, type)
            if (type !in sender) return SyncTypeRejection(SyncTypeRejection.Reason.UNADVERTISED, type)
            if (type !in receiver) return SyncTypeRejection(SyncTypeRejection.Reason.UNSUPPORTED, type)
        }
        return null
    }

    /**
     * The check before applying: [checkPlan], then the set recomputed from the validated records must equal the declared
     * one. The first recomputed type that is not declared is reported before the first declared type no record uses.
     */
    fun checkManifest(requiredTypes: List<String>, manifest: SyncManifest, direction: SyncPlanDirection): SyncTypeRejection? {
        checkPlan(requiredTypes, direction)?.let { return it }
        val recomputed = manifest.requiredTypes
        val declared = requiredTypes.toSet()
        val used = recomputed.toSet()
        recomputed.firstOrNull { it !in declared }?.let { return SyncTypeRejection(SyncTypeRejection.Reason.UNDECLARED, it) }
        requiredTypes.firstOrNull { it !in used }?.let { return SyncTypeRejection(SyncTypeRejection.Reason.OVERDECLARED, it) }
        return null
    }

    companion object {
        /** True when the type ID's namespace (the part before the first dot) is exactly [app]. */
        fun belongs(type: String, app: String): Boolean {
            val dot = type.indexOf('.')
            return dot >= 0 && type.substring(0, dot) == app
        }
    }
}
