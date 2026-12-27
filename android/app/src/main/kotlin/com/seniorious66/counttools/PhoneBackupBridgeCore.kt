package com.seniorious66.counttools

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterOutputStream
import java.io.IOException
import java.io.OutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipInputStream
import java.util.zip.ZipOutputStream
import javax.xml.parsers.DocumentBuilderFactory

/**
 * Pure JVM/Kotlin core for the PhoneBackup ContentProvider bridge (protocol v1).
 * Kept free of Android framework types so every security, ZIP, XML and atomic-swap
 * invariant can be verified directly with host JVM unit tests without extra dependencies.
 */
object PhoneBackupBridgeCore {
    const val BRIDGE_VERSION = 1
    const val BRIDGE_FORMAT = "counttools-flutter-zip-v1"
    const val MAX_BACKUP_ZIP_BYTES = 128L * 1024L * 1024L
    const val MAX_RESTORE_UNCOMPRESSED_BYTES = 256L * 1024L * 1024L
    const val MAX_RESTORE_ENTRIES = 4096
    const val DATABASE_FILENAME = "user_database.db"
    const val APP_FLUTTER_PREFIX = "app_flutter/"
    const val PREFS_ZIP_ENTRY = "shared_prefs/FlutterSharedPreferences.xml"
    const val MIN_SCHEMA_VERSION = 1
    const val MAX_SCHEMA_VERSION = 10

    private val SQLITE_MAGIC = "SQLite format 3\u0000".toByteArray(Charsets.US_ASCII)
    private val AUXILIARY_SUFFIXES = listOf(".db-wal", ".db-shm", ".db-journal", ".tmp")
    private const val RECOVERY_DIR_SUFFIX = ".cheki-recovery"
    private const val RECOVERY_JOURNAL_NAME = "transaction.json"

    /**
     * Trusted PhoneBackup client allowlist: package name -> signing certificate SHA-256 bytes.
     * Public certificate digest per APP_DATA_BRIDGE_GUIDE §1.2 (not a secret).
     */
    val TRUSTED_CALLERS: Map<String, ByteArray> = mapOf(
        "com.seniorious66.phonebackup.s25" to hexToBytes(
            "082e1c793707ddaef2477a2237f0d1f8fa3f0b18049324d816da68e43675f221"
        ),
    )

    fun hexToBytes(hex: String): ByteArray {
        val clean = hex.trim()
        require(clean.length == 64 && clean.length % 2 == 0) { "Invalid SHA-256 hex length" }
        return ByteArray(clean.length / 2) { i ->
            val hi = Character.digit(clean[i * 2], 16)
            val lo = Character.digit(clean[i * 2 + 1], 16)
            require(hi >= 0 && lo >= 0) { "Invalid hex character" }
            ((hi shl 4) or lo).toByte()
        }
    }

    fun isTrustedCaller(
        callingPackage: String?,
        allowlist: Map<String, ByteArray> = TRUSTED_CALLERS,
        certVerifier: (packageName: String, expectedSha256: ByteArray) -> Boolean,
    ): Boolean {
        if (callingPackage.isNullOrBlank()) return false
        val expectedCert = allowlist[callingPackage] ?: return false
        return certVerifier(callingPackage, expectedCert)
    }

    fun isSafeRelativePath(path: String): Boolean {
        if (path.isEmpty() ||
            path.startsWith("/") ||
            path.endsWith("/") ||
            path.contains("\\") ||
            path.contains(":") ||
            path.contains('\u0000')
        ) {
            return false
        }
        return path.split('/').none { seg -> seg.isEmpty() || seg == "." || seg == ".." }
    }

    fun isSkippedAuxiliaryFile(relativePath: String): Boolean {
        val lower = relativePath.lowercase()
        return AUXILIARY_SUFFIXES.any { lower.endsWith(it) }
    }

    fun isSymlink(file: File): Boolean {
        val parent = file.parentFile
        val normalized = if (parent != null) File(parent.canonicalFile, file.name) else file
        return normalized.canonicalFile != normalized.absoluteFile
    }

    fun validateRecoveryLockAbsent(flutterDir: File) {
        val recoveryDir = File("${flutterDir.path}$RECOVERY_DIR_SUFFIX")
        val journal = File(recoveryDir, RECOVERY_JOURNAL_NAME)
        if (journal.exists()) {
            throw IllegalStateException("Built-in recovery transaction in progress")
        }
    }

    fun hasSqliteHeader(file: File): Boolean {
        if (!file.isFile || file.length() < 100L) return false
        val header = ByteArray(SQLITE_MAGIC.size)
        FileInputStream(file).use { input ->
            var offset = 0
            while (offset < header.size) {
                val n = input.read(header, offset, header.size - offset)
                if (n < 0) return false
                offset += n
            }
        }
        return header.contentEquals(SQLITE_MAGIC)
    }

    fun validatePrefsXml(file: File) {
        if (!file.isFile || file.length() <= 0L) {
            throw IllegalArgumentException("SharedPreferences XML file is empty")
        }
        val rawText = file.readText(Charsets.UTF_8)
        val upper = rawText.uppercase()
        if (upper.contains("<!DOCTYPE") || upper.contains("<!ENTITY")) {
            throw IllegalArgumentException("Disallowed XML DOCTYPE/ENTITY declaration")
        }
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = false
            isValidating = false
            isExpandEntityReferences = false
            runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
            runCatching { setFeature("http://xml.org/sax/features/external-general-entities", false) }
            runCatching { setFeature("http://xml.org/sax/features/external-parameter-entities", false) }
            runCatching { isXIncludeAware = false }
        }
        val doc = factory.newDocumentBuilder().parse(file)
        val rootTag = doc.documentElement?.tagName
        if (rootTag != "map") {
            throw IllegalArgumentException("Invalid SharedPreferences XML root element: $rootTag")
        }
    }

    /**
     * Streams all regular files under `app_flutter/` (excluding WAL/SHM/journal/tmp/symlinks)
     * and optional `shared_prefs/FlutterSharedPreferences.xml` into [output] as a ZIP archive.
     */
    fun packBackupZip(
        flutterDir: File,
        prefsFile: File?,
        output: OutputStream,
        maxBytes: Long = MAX_BACKUP_ZIP_BYTES,
    ): Long {
        validateRecoveryLockAbsent(flutterDir)
        if (!flutterDir.isDirectory || isSymlink(flutterDir)) {
            throw IOException("app_flutter directory is missing or invalid")
        }
        val baseCanonical = flutterDir.canonicalFile
        val entries = mutableListOf<Pair<String, File>>()
        collectFiles(baseCanonical, flutterDir, "", entries)
        entries.sortBy { it.first }

        if (entries.none { it.first == DATABASE_FILENAME }) {
            throw IOException("$DATABASE_FILENAME is missing in app_flutter")
        }

        val limitedOut = SizeLimitedOutputStream(output, maxBytes)
        val bufferedOut = BufferedOutputStream(limitedOut)
        val zos = ZipOutputStream(bufferedOut)
        val buffer = ByteArray(32 * 1024)
        for ((relPath, file) in entries) {
            writeZipFile(zos, "$APP_FLUTTER_PREFIX$relPath", file, buffer)
        }
        if (prefsFile != null && prefsFile.isFile && !isSymlink(prefsFile)) {
            writeZipFile(zos, PREFS_ZIP_ENTRY, prefsFile, buffer)
        }
        zos.finish()
        zos.flush()
        bufferedOut.flush()
        return limitedOut.bytesWritten
    }

    private fun collectFiles(
        baseCanonical: File,
        dir: File,
        prefix: String,
        out: MutableList<Pair<String, File>>,
    ) {
        val children = dir.listFiles() ?: return
        children.sortBy { it.name }
        for (child in children) {
            if (isSymlink(child)) continue
            val canonical = child.canonicalFile
            val basePrefix = baseCanonical.path + File.separator
            if (!canonical.path.startsWith(basePrefix)) continue
            val relPath = if (prefix.isEmpty()) child.name else "$prefix/${child.name}"
            if (child.isDirectory) {
                collectFiles(baseCanonical, child, relPath, out)
            } else if (child.isFile) {
                if (isSkippedAuxiliaryFile(relPath)) continue
                if (!isSafeRelativePath(relPath)) continue
                out += relPath to child
            }
        }
    }

    private fun writeZipFile(zos: ZipOutputStream, entryName: String, file: File, buffer: ByteArray) {
        val entry = ZipEntry(entryName).apply {
            time = file.lastModified()
        }
        zos.putNextEntry(entry)
        FileInputStream(file).use { fis ->
            while (true) {
                val n = fis.read(buffer)
                if (n < 0) break
                zos.write(buffer, 0, n)
            }
        }
        zos.closeEntry()
    }

    /**
     * Validates and atomically restores [zipFile] into [flutterDir] and [prefsFile].
     * Retains previous generation during swap and rolls back automatically on any failure.
     */
    fun restoreFromZip(
        zipFile: File,
        flutterDir: File,
        prefsFile: File,
        dbValidator: (File) -> Unit,
        maxZipBytes: Long = MAX_BACKUP_ZIP_BYTES,
        maxUncompressedBytes: Long = MAX_RESTORE_UNCOMPRESSED_BYTES,
        maxEntries: Int = MAX_RESTORE_ENTRIES,
        faultHook: ((String) -> Unit)? = null,
    ) {
        validateRecoveryLockAbsent(flutterDir)
        if (!zipFile.isFile || zipFile.length() <= 0L || zipFile.length() > maxZipBytes) {
            throw IllegalArgumentException("Backup archive missing, empty, or exceeds size limit")
        }
        val dataDir = flutterDir.parentFile
            ?: throw IllegalStateException("Cannot resolve parent directory of app_flutter")
        if (!dataDir.isDirectory) {
            throw IllegalStateException("Parent data directory does not exist")
        }

        val stamp = "${System.currentTimeMillis()}-${System.nanoTime()}"
        val stagingRoot = File(dataDir, "${flutterDir.name}.bridge-staging-$stamp")
        val stagingFlutter = File(stagingRoot, "app_flutter")
        val stagingPrefs = File(stagingRoot, "FlutterSharedPreferences.xml")
        if (!stagingFlutter.mkdirs()) {
            throw IOException("Failed to create restore staging directory")
        }

        var hasPrefsEntry = false
        try {
            extractAndValidateZip(
                zipFile = zipFile,
                stagingFlutter = stagingFlutter,
                stagingPrefs = stagingPrefs,
                maxUncompressedBytes = maxUncompressedBytes,
                maxEntries = maxEntries,
                onPrefsExtracted = { hasPrefsEntry = true },
            )

            val stagedDb = File(stagingFlutter, DATABASE_FILENAME)
            if (!hasSqliteHeader(stagedDb)) {
                throw IllegalArgumentException("Missing or invalid SQLite header in $DATABASE_FILENAME")
            }
            dbValidator(stagedDb)
            if (hasPrefsEntry) {
                validatePrefsXml(stagingPrefs)
            }

            // Re-check built-in recovery lock right before swap.
            validateRecoveryLockAbsent(flutterDir)

            atomicSwapWithRollback(
                flutterDir = flutterDir,
                prefsFile = prefsFile,
                stagingFlutter = stagingFlutter,
                stagingPrefs = if (hasPrefsEntry) stagingPrefs else null,
                stamp = stamp,
                faultHook = faultHook,
            )
        } finally {
            stagingRoot.deleteRecursively()
        }
    }

    private fun extractAndValidateZip(
        zipFile: File,
        stagingFlutter: File,
        stagingPrefs: File,
        maxUncompressedBytes: Long,
        maxEntries: Int,
        onPrefsExtracted: () -> Unit,
    ) {
        val stagingFlutterCanonical = stagingFlutter.canonicalFile
        val seenEntries = HashSet<String>()
        var entryCount = 0
        var totalUncompressed = 0L
        val buffer = ByteArray(32 * 1024)

        ZipInputStream(BufferedInputStream(FileInputStream(zipFile))).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                entryCount++
                if (entryCount > maxEntries) {
                    throw IllegalArgumentException("Backup archive exceeds max entry count")
                }
                val rawName = entry.name
                if (entry.isDirectory) {
                    val dirPath = rawName.trimEnd('/')
                    when {
                        dirPath == "app_flutter" || dirPath == "shared_prefs" -> Unit
                        dirPath.startsWith(APP_FLUTTER_PREFIX) -> {
                            val rel = dirPath.removePrefix(APP_FLUTTER_PREFIX)
                            if (!isSafeRelativePath(rel)) {
                                throw IllegalArgumentException("Invalid directory path in archive: $rawName")
                            }
                            val targetDir = File(stagingFlutter, rel)
                            ensureWithinBase(stagingFlutterCanonical, targetDir)
                            targetDir.mkdirs()
                        }
                        else -> throw IllegalArgumentException("Disallowed directory in archive: $rawName")
                    }
                    zis.closeEntry()
                    continue
                }

                if (!seenEntries.add(rawName)) {
                    throw IllegalArgumentException("Duplicate archive entry: $rawName")
                }

                val targetFile: File = when {
                    rawName == PREFS_ZIP_ENTRY -> {
                        onPrefsExtracted()
                        stagingPrefs
                    }
                    rawName.startsWith(APP_FLUTTER_PREFIX) -> {
                        val rel = rawName.removePrefix(APP_FLUTTER_PREFIX)
                        if (!isSafeRelativePath(rel)) {
                            throw IllegalArgumentException("Invalid path in archive: $rawName")
                        }
                        if (isSkippedAuxiliaryFile(rel)) {
                            throw IllegalArgumentException("Disallowed SQLite auxiliary/temp file in archive: $rawName")
                        }
                        val dest = File(stagingFlutter, rel)
                        ensureWithinBase(stagingFlutterCanonical, dest)
                        dest
                    }
                    else -> throw IllegalArgumentException("Disallowed archive entry: $rawName")
                }

                targetFile.parentFile?.mkdirs()
                FileOutputStream(targetFile).use { fos ->
                    while (true) {
                        val n = zis.read(buffer)
                        if (n < 0) break
                        totalUncompressed += n
                        if (totalUncompressed > maxUncompressedBytes) {
                            throw IllegalArgumentException("Backup archive exceeds uncompressed size limit")
                        }
                        fos.write(buffer, 0, n)
                    }
                    fos.fd.sync()
                }
                zis.closeEntry()
            }
        }
    }

    private fun ensureWithinBase(baseCanonical: File, target: File) {
        val targetCanonical = target.canonicalFile
        val basePrefix = baseCanonical.path + File.separator
        if (targetCanonical != baseCanonical && !targetCanonical.path.startsWith(basePrefix)) {
            throw IllegalArgumentException("Path traversal detected: ${target.path}")
        }
    }

    private fun atomicSwapWithRollback(
        flutterDir: File,
        prefsFile: File,
        stagingFlutter: File,
        stagingPrefs: File?,
        stamp: String,
        faultHook: ((String) -> Unit)?,
    ) {
        val dataDir = flutterDir.parentFile!!
        val prevFlutter = File(dataDir, "${flutterDir.name}.bridge-prev-$stamp")
        val prefsDir = prefsFile.parentFile
        val prevPrefs = if (prefsDir != null) File(prefsDir, "${prefsFile.name}.bridge-prev-$stamp") else null
        val prefsTmp = if (prefsDir != null) File(prefsDir, "${prefsFile.name}.bridge-tmp-$stamp") else null
        val prefsBak = if (prefsDir != null) File(prefsDir, "${prefsFile.name}.bak") else null

        var movedOldFlutter = false
        var installedNewFlutter = false
        var movedOldPrefs = false
        var installedNewPrefs = false

        try {
            if (flutterDir.exists()) {
                if (!flutterDir.renameTo(prevFlutter)) {
                    throw IOException("Failed to move existing app_flutter aside")
                }
                movedOldFlutter = true
            }
            faultHook?.invoke("after-move-old-flutter")

            if (!stagingFlutter.renameTo(flutterDir)) {
                throw IOException("Failed to install staged app_flutter")
            }
            installedNewFlutter = true
            faultHook?.invoke("after-install-new-flutter")

            if (prefsDir != null) {
                prefsDir.mkdirs()
                if (stagingPrefs != null && prefsTmp != null) {
                    FileInputStream(stagingPrefs).use { input ->
                        FileOutputStream(prefsTmp).use { output ->
                            input.copyTo(output, 32 * 1024)
                            output.fd.sync()
                        }
                    }
                }
                if (prefsFile.exists() && prevPrefs != null) {
                    if (!prefsFile.renameTo(prevPrefs)) {
                        throw IOException("Failed to move existing SharedPreferences aside")
                    }
                    movedOldPrefs = true
                }
                faultHook?.invoke("after-move-old-prefs")

                if (stagingPrefs != null && prefsTmp != null) {
                    if (!prefsTmp.renameTo(prefsFile)) {
                        throw IOException("Failed to install staged SharedPreferences")
                    }
                    installedNewPrefs = true
                }
                if (prefsBak != null && prefsBak.exists()) {
                    prefsBak.delete()
                }
            }
            faultHook?.invoke("after-swap-prefs")
        } catch (t: Throwable) {
            // Roll back preferences first.
            if (installedNewPrefs && prefsFile.exists()) {
                prefsFile.delete()
            }
            if (movedOldPrefs && prevPrefs != null && prevPrefs.exists()) {
                prevPrefs.renameTo(prefsFile)
            }
            prefsTmp?.delete()

            // Roll back app_flutter directory.
            if (installedNewFlutter && flutterDir.exists()) {
                flutterDir.deleteRecursively()
            }
            if (movedOldFlutter && prevFlutter.exists()) {
                prevFlutter.renameTo(flutterDir)
            }
            throw t
        }

        // Best-effort cleanup of previous generation copies after full swap succeeded.
        if (prevFlutter.exists()) prevFlutter.deleteRecursively()
        if (prevPrefs != null && prevPrefs.exists()) prevPrefs.delete()
    }

    private class SizeLimitedOutputStream(
        out: OutputStream,
        private val maxBytes: Long,
    ) : FilterOutputStream(out) {
        var bytesWritten: Long = 0L
            private set

        override fun write(b: Int) {
            if (bytesWritten + 1L > maxBytes) {
                throw IOException("Backup archive exceeds max size ($maxBytes bytes)")
            }
            out.write(b)
            bytesWritten += 1L
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            if (len <= 0) return
            if (bytesWritten + len > maxBytes) {
                throw IOException("Backup archive exceeds max size ($maxBytes bytes)")
            }
            out.write(b, off, len)
            bytesWritten += len
        }
    }
}
