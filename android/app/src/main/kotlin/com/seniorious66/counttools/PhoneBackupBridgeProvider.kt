package com.seniorious66.counttools

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.ReentrantLock

/**
 * Android ContentProvider exposing the PhoneBackup v1 app-data bridge protocol for Cheki账本.
 *
 * Security model:
 * - Exported for PhoneBackup discovery via `*.phonebackup.bridge` + `BRIDGE_VERSION=1` meta-data.
 * - Every entry point strictly verifies [callingPackage] + signing certificate SHA-256 via
 *   [PackageManager.hasSigningCertificate] (API 28+). Untrusted callers immediately receive
 *   [SecurityException].
 */
class PhoneBackupBridgeProvider : ContentProvider() {
    companion object {
        private val ioLock = ReentrantLock()
        private const val LOCK_TIMEOUT_SECONDS = 5L
        private const val CHECKPOINT_MAX_ATTEMPTS = 3
        private const val CHECKPOINT_RETRY_DELAY_MS = 200L
        private const val PROCESS_EXIT_DELAY_MS = 300L
    }

    override fun onCreate(): Boolean = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        enforceTrustedCaller()
        if (method != "ping") {
            throw UnsupportedOperationException("Unsupported bridge method: $method")
        }
        return Bundle().apply {
            putBoolean("ok", true)
            putInt("bridgeVersion", PhoneBackupBridgeCore.BRIDGE_VERSION)
            putString("format", PhoneBackupBridgeCore.BRIDGE_FORMAT)
        }
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val ctx = enforceTrustedCaller()
        return when (uri.path) {
            "/backup" -> {
                if (mode != "r") {
                    throw IllegalArgumentException("Unsupported mode for /backup: $mode")
                }
                handleBackup(ctx)
            }
            "/restore" -> {
                if (mode != "w" && mode != "wt") {
                    throw IllegalArgumentException("Unsupported mode for /restore: $mode")
                }
                handleRestore(ctx)
            }
            else -> throw FileNotFoundException("Unknown bridge path: ${uri.path}")
        }
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        enforceTrustedCaller()
        throw UnsupportedOperationException("Unsupported bridge operation")
    }

    override fun getType(uri: Uri): String? {
        enforceTrustedCaller()
        throw UnsupportedOperationException("Unsupported bridge operation")
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? {
        enforceTrustedCaller()
        throw UnsupportedOperationException("Unsupported bridge operation")
    }

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int {
        enforceTrustedCaller()
        throw UnsupportedOperationException("Unsupported bridge operation")
    }

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int {
        enforceTrustedCaller()
        throw UnsupportedOperationException("Unsupported bridge operation")
    }

    private fun enforceTrustedCaller(): Context {
        val ctx = context ?: throw IllegalStateException("Provider context unavailable")
        val caller = callingPackage
        val trusted = PhoneBackupBridgeCore.isTrustedCaller(caller) { pkg, expectedSha256 ->
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
                false
            } else {
                ctx.packageManager.hasSigningCertificate(
                    pkg,
                    expectedSha256,
                    PackageManager.CERT_INPUT_SHA256,
                )
            }
        }
        if (!trusted) {
            throw SecurityException("Unauthorized backup caller")
        }
        return ctx
    }

    private fun flutterDir(ctx: Context): File = ctx.getDir("flutter", Context.MODE_PRIVATE)

    private fun prefsFile(ctx: Context): File =
        File(ctx.applicationInfo.dataDir, PhoneBackupBridgeCore.PREFS_ZIP_ENTRY)

    private fun handleBackup(ctx: Context): ParcelFileDescriptor {
        if (!ioLock.tryLock(LOCK_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
            throw IllegalStateException("Another backup or restore operation is already in progress")
        }
        var handoffToThread = false
        try {
            val flutter = flutterDir(ctx)
            val prefs = prefsFile(ctx)
            PhoneBackupBridgeCore.validateRecoveryLockAbsent(flutter)

            val dbFile = File(flutter, PhoneBackupBridgeCore.DATABASE_FILENAME)
            if (!dbFile.isFile) {
                throw FileNotFoundException("${PhoneBackupBridgeCore.DATABASE_FILENAME} not found")
            }
            checkpointAndVerifyDatabase(dbFile)

            val pipe = ParcelFileDescriptor.createReliablePipe()
            val readEnd = pipe[0]
            val writeEnd = pipe[1]

            Thread({
                try {
                    val out = FileOutputStream(writeEnd.fileDescriptor)
                    PhoneBackupBridgeCore.packBackupZip(flutter, prefs, out)
                    out.flush()
                    writeEnd.close()
                } catch (t: Throwable) {
                    runCatching { writeEnd.closeWithError(t.message ?: t.javaClass.simpleName) }
                } finally {
                    ioLock.unlock()
                }
            }, "cheki-bridge-backup").start()
            handoffToThread = true
            return readEnd
        } finally {
            if (!handoffToThread) {
                ioLock.unlock()
            }
        }
    }

    private fun handleRestore(ctx: Context): ParcelFileDescriptor {
        if (!ioLock.tryLock(LOCK_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
            throw IllegalStateException("Another backup or restore operation is already in progress")
        }
        var handoffToThread = false
        try {
            val flutter = flutterDir(ctx)
            val prefs = prefsFile(ctx)
            PhoneBackupBridgeCore.validateRecoveryLockAbsent(flutter)

            val pipe = ParcelFileDescriptor.createReliablePipe()
            val readEnd = pipe[0]
            val writeEnd = pipe[1]

            Thread({
                var tempZip: File? = null
                var restoreSucceeded = false
                try {
                    tempZip = File.createTempFile("bridge-restore-", ".zip", ctx.cacheDir)
                    var totalBytes = 0L
                    val buffer = ByteArray(32 * 1024)
                    val input = FileInputStream(readEnd.fileDescriptor)
                    FileOutputStream(tempZip).use { out ->
                        while (true) {
                            val n = input.read(buffer)
                            if (n < 0) break
                            totalBytes += n
                            if (totalBytes > PhoneBackupBridgeCore.MAX_BACKUP_ZIP_BYTES) {
                                throw IOException("Incoming backup archive exceeds size limit")
                            }
                            out.write(buffer, 0, n)
                        }
                        out.fd.sync()
                    }

                    PhoneBackupBridgeCore.restoreFromZip(
                        zipFile = tempZip,
                        flutterDir = flutter,
                        prefsFile = prefs,
                        dbValidator = ::validateStagedDatabase,
                    )
                    restoreSucceeded = true
                    readEnd.close()
                } catch (t: Throwable) {
                    runCatching { readEnd.closeWithError(t.message ?: t.javaClass.simpleName) }
                } finally {
                    tempZip?.delete()
                    ioLock.unlock()
                    if (restoreSucceeded) {
                        scheduleProcessRestart()
                    }
                }
            }, "cheki-bridge-restore").start()
            handoffToThread = true
            return writeEnd
        } finally {
            if (!handoffToThread) {
                ioLock.unlock()
            }
        }
    }

    private fun checkpointAndVerifyDatabase(dbFile: File) {
        val db = SQLiteDatabase.openDatabase(
            dbFile.path,
            null,
            SQLiteDatabase.OPEN_READWRITE,
        )
        try {
            db.rawQuery("PRAGMA busy_timeout = 3000", null).close()
            var busy = 1
            for (attempt in 1..CHECKPOINT_MAX_ATTEMPTS) {
                db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use { cursor ->
                    if (!cursor.moveToFirst()) {
                        throw IllegalStateException("SQLite WAL checkpoint returned no status")
                    }
                    busy = cursor.getInt(0)
                }
                if (busy == 0) break
                if (attempt < CHECKPOINT_MAX_ATTEMPTS) {
                    Thread.sleep(CHECKPOINT_RETRY_DELAY_MS)
                }
            }
            if (busy != 0) {
                throw IllegalStateException("SQLite WAL checkpoint busy; retry when app is idle")
            }
            db.rawQuery("PRAGMA quick_check", null).use { cursor ->
                if (!cursor.moveToFirst() || cursor.getString(0) != "ok") {
                    throw IllegalStateException("SQLite quick_check failed before backup")
                }
            }
        } finally {
            db.close()
        }
    }

    private fun validateStagedDatabase(stagedDb: File) {
        val db = SQLiteDatabase.openDatabase(
            stagedDb.path,
            null,
            SQLiteDatabase.OPEN_READONLY,
        )
        try {
            db.rawQuery("PRAGMA quick_check", null).use { cursor ->
                if (!cursor.moveToFirst() || cursor.getString(0) != "ok") {
                    throw IllegalArgumentException("Staged database failed PRAGMA quick_check")
                }
            }
            val version = db.rawQuery("PRAGMA user_version", null).use { cursor ->
                if (!cursor.moveToFirst()) 0 else cursor.getInt(0)
            }
            if (version < PhoneBackupBridgeCore.MIN_SCHEMA_VERSION ||
                version > PhoneBackupBridgeCore.MAX_SCHEMA_VERSION
            ) {
                throw IllegalArgumentException("Unsupported staged database schema version: $version")
            }
            val hasCoreTable = db.rawQuery(
                "SELECT name FROM sqlite_master WHERE type='table' AND name='item_data'",
                null,
            ).use { cursor ->
                cursor.moveToFirst()
            }
            if (!hasCoreTable) {
                throw IllegalArgumentException("Staged database is missing Cheki core table item_data")
            }
        } finally {
            db.close()
        }
    }

    private fun scheduleProcessRestart() {
        Thread({
            runCatching { Thread.sleep(PROCESS_EXIT_DELAY_MS) }
            Process.killProcess(Process.myPid())
        }, "cheki-bridge-restart").apply {
            isDaemon = true
            start()
        }
    }
}
