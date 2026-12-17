package dev.mochila.sync

import java.io.File
import java.io.RandomAccessFile

/** Objects of incoming plans staged as private files `<hash>.part`. Swift twin: `SyncFileStaging`. */
class SyncFileStaging(val directory: File) : SyncStaging {
    private val verified = HashSet<Sha256Hex>()

    init {
        directory.mkdirs()
    }

    fun fileOf(hash: Sha256Hex) = directory.resolve(SqlSyncStore.stagedName(hash))

    /** Removes staged files that no pending transfer references. */
    fun removeOrphans(keeping: Set<Sha256Hex>) {
        directory.listFiles()?.filter { it.name.endsWith(".part") }?.forEach { f ->
            val hash = Sha256Hex.parse(f.name.removeSuffix(".part"))
            if (hash == null || hash !in keeping) f.delete()
        }
    }

    fun stagedLength(hash: Sha256Hex): Long = fileOf(hash).let { if (it.exists()) it.length() else 0 }

    /** Opens the staged file truncated to [offset], positioned at its end. */
    internal fun open(hash: Sha256Hex, offset: Long): RandomAccessFile =
        RandomAccessFile(fileOf(hash), "rw").apply {
            setLength(offset)
            seek(offset)
        }

    internal fun digest(hash: Sha256Hex) = Sha256Hex.digest(fileOf(hash).readBytes())
    internal fun markVerified(hash: Sha256Hex) {
        verified += hash
    }

    fun remove(hash: Sha256Hex) {
        verified -= hash
        fileOf(hash).delete()
    }

    override fun contains(hash: Sha256Hex) = hash in verified

    override fun data(hash: Sha256Hex): ByteArray {
        if (hash !in verified) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "staging")
        return fileOf(hash).readBytes()
    }

    override fun file(hash: Sha256Hex): File {
        if (hash !in verified) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "staging")
        return fileOf(hash)
    }
}
