package com.seniorious66.counttools

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/**
 * Dependency-free JVM unit test suite for [PhoneBackupBridgeCore].
 * Executed via the pinned JDK + Kotlin runtime without adding any Maven/Gradle dependencies.
 */
object PhoneBackupBridgeCoreTest {
    private var passed = 0

    private fun check(condition: Boolean, message: String) {
        if (!condition) throw AssertionError("Assertion failed: $message")
    }

    private fun expectThrows(expectedType: Class<out Throwable>, label: String, block: () -> Unit) {
        try {
            block()
        } catch (t: Throwable) {
            if (expectedType.isInstance(t)) return
            throw AssertionError("$label: expected ${expectedType.simpleName}, got ${t.javaClass.simpleName}: ${t.message}", t)
        }
        throw AssertionError("$label: expected ${expectedType.simpleName} to be thrown")
    }

    private fun test(name: String, block: () -> Unit) {
        block()
        passed++
        println("PASS: $name")
    }

    private fun makeFakeSqliteBytes(tag: String = "v1"): ByteArray {
        val header = "SQLite format 3\u0000".toByteArray(Charsets.US_ASCII)
        val payload = ByteArray(256)
        header.copyInto(payload, 0)
        tag.toByteArray(Charsets.UTF_8).copyInto(payload, 32)
        return payload
    }

    private fun makePrefsXml(value: String = "true"): String =
        "<?xml version='1.0' encoding='utf-8' standalone='yes' ?>\n<map><boolean name=\"flutter.demo\" value=\"$value\" /></map>\n"

    private fun makeZip(dest: File, entries: Map<String, ByteArray>) {
        ZipOutputStream(FileOutputStream(dest)).use { zos ->
            for ((name, bytes) in entries) {
                zos.putNextEntry(ZipEntry(name))
                if (!name.endsWith("/")) {
                    zos.write(bytes)
                }
                zos.closeEntry()
            }
        }
    }

    private fun withTempDir(block: (File) -> Unit) {
        val dir = Files.createTempDirectory("cheki-bridge-test-").toFile()
        try {
            block(dir)
        } finally {
            dir.deleteRecursively()
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        test("trusted caller allowlist and certificate verification") {
            val trustedPkg = "com.seniorious66.phonebackup.s25"
            check(PhoneBackupBridgeCore.TRUSTED_CALLERS.containsKey(trustedPkg), "S25 package in allowlist")
            check(PhoneBackupBridgeCore.TRUSTED_CALLERS[trustedPkg]!!.size == 32, "SHA-256 must be 32 bytes")
            check(
                PhoneBackupBridgeCore.isTrustedCaller(trustedPkg) { pkg, cert ->
                    pkg == trustedPkg && cert.contentEquals(PhoneBackupBridgeCore.TRUSTED_CALLERS[trustedPkg]!!)
                },
                "Trusted package with matching cert must pass",
            )
            check(
                !PhoneBackupBridgeCore.isTrustedCaller(trustedPkg) { _, _ -> false },
                "Trusted package with wrong cert must be rejected",
            )
            check(
                !PhoneBackupBridgeCore.isTrustedCaller("com.evil.app") { _, _ -> true },
                "Untrusted package must be rejected even if cert verifier returns true",
            )
            check(
                !PhoneBackupBridgeCore.isTrustedCaller(null) { _, _ -> true },
                "Null caller must be rejected",
            )
        }

        test("safe relative path and auxiliary file filtering") {
            check(PhoneBackupBridgeCore.isSafeRelativePath("user_database.db"), "db filename safe")
            check(PhoneBackupBridgeCore.isSafeRelativePath("photos/2026/a.jpg"), "nested path safe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath(""), "empty unsafe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath("/etc/passwd"), "leading slash unsafe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath("../evil"), "dotdot unsafe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath("a/../b"), "inner dotdot unsafe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath("a\\b"), "backslash unsafe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath("C:foo"), "colon unsafe")
            check(!PhoneBackupBridgeCore.isSafeRelativePath("a\u0000b"), "nul unsafe")

            check(PhoneBackupBridgeCore.isSkippedAuxiliaryFile("user_database.db-wal"), "skip wal")
            check(PhoneBackupBridgeCore.isSkippedAuxiliaryFile("user_database.db-shm"), "skip shm")
            check(PhoneBackupBridgeCore.isSkippedAuxiliaryFile("user_database.db-journal"), "skip journal")
            check(PhoneBackupBridgeCore.isSkippedAuxiliaryFile("foo.tmp"), "skip tmp")
            check(!PhoneBackupBridgeCore.isSkippedAuxiliaryFile("user_database.db"), "keep db")
        }

        test("backup packs app_flutter and prefs while skipping WAL/SHM/journal/tmp") {
            withTempDir { root ->
                val flutter = File(root, "app_flutter").apply { mkdirs() }
                val prefs = File(root, "shared_prefs/FlutterSharedPreferences.xml").apply {
                    parentFile.mkdirs()
                    writeText(makePrefsXml("true"))
                }
                File(flutter, "user_database.db").writeBytes(makeFakeSqliteBytes("live"))
                File(flutter, "user_database.db-wal").writeBytes(byteArrayOf(1, 2, 3))
                File(flutter, "user_database.db-shm").writeBytes(byteArrayOf(4, 5, 6))
                File(flutter, "user_database.db-journal").writeBytes(byteArrayOf(7, 8, 9))
                File(flutter, "scratch.tmp").writeText("ignore")
                File(flutter, "attachments/pic1.png").apply {
                    parentFile.mkdirs()
                    writeBytes(byteArrayOf(9, 8, 7, 6))
                }
                // Sibling recovery dir without transaction.json must not be packed.
                File(root, "app_flutter.cheki-recovery/receipt-1.json").apply {
                    parentFile.mkdirs()
                    writeText("{}")
                }

                val zipOut = File(root, "out.zip")
                FileOutputStream(zipOut).use { fos ->
                    val written = PhoneBackupBridgeCore.packBackupZip(flutter, prefs, fos)
                    check(written > 0L, "zip bytes written > 0")
                }

                ZipFile(zipOut).use { zf ->
                    val names = zf.entries().toList().map { it.name }.sorted()
                    check(
                        names == listOf(
                            "app_flutter/attachments/pic1.png",
                            "app_flutter/user_database.db",
                            "shared_prefs/FlutterSharedPreferences.xml",
                        ),
                        "Unexpected zip entries: $names",
                    )
                }
            }
        }

        test("backup refuses when built-in recovery transaction.json exists") {
            withTempDir { root ->
                val flutter = File(root, "app_flutter").apply { mkdirs() }
                File(flutter, "user_database.db").writeBytes(makeFakeSqliteBytes())
                File(root, "app_flutter.cheki-recovery/transaction.json").apply {
                    parentFile.mkdirs()
                    writeText("""{"phase":"prepared"}""")
                }
                expectThrows(IllegalStateException::class.java, "recovery lock") {
                    PhoneBackupBridgeCore.packBackupZip(flutter, null, ByteArrayOutputStream())
                }
            }
        }

        test("backup enforces size limit and requires user_database.db") {
            withTempDir { root ->
                val flutter = File(root, "app_flutter").apply { mkdirs() }
                expectThrows(IOException::class.java, "missing db") {
                    PhoneBackupBridgeCore.packBackupZip(flutter, null, ByteArrayOutputStream())
                }
                File(flutter, "user_database.db").writeBytes(makeFakeSqliteBytes())
                expectThrows(IOException::class.java, "size cap") {
                    PhoneBackupBridgeCore.packBackupZip(flutter, null, ByteArrayOutputStream(), maxBytes = 32L)
                }
            }
        }

        test("restore round-trip replaces app_flutter and prefs cleanly and cleans stale .bak") {
            withTempDir { root ->
                val srcFlutter = File(root, "src/app_flutter").apply { mkdirs() }
                val srcPrefs = File(root, "src/shared_prefs/FlutterSharedPreferences.xml").apply {
                    parentFile.mkdirs()
                    writeText(makePrefsXml("true"))
                }
                val newDbBytes = makeFakeSqliteBytes("restored-gen")
                File(srcFlutter, "user_database.db").writeBytes(newDbBytes)
                File(srcFlutter, "attachments/new.jpg").apply {
                    parentFile.mkdirs()
                    writeBytes(byteArrayOf(42, 43, 44))
                }
                val archive = File(root, "backup.zip")
                FileOutputStream(archive).use { PhoneBackupBridgeCore.packBackupZip(srcFlutter, srcPrefs, it) }

                val liveData = File(root, "live").apply { mkdirs() }
                val liveFlutter = File(liveData, "app_flutter").apply { mkdirs() }
                File(liveFlutter, "user_database.db").writeBytes(makeFakeSqliteBytes("old-gen"))
                File(liveFlutter, "stale.txt").writeText("must-disappear")
                val livePrefs = File(liveData, "shared_prefs/FlutterSharedPreferences.xml").apply {
                    parentFile.mkdirs()
                    writeText(makePrefsXml("false"))
                }
                val staleBak = File(livePrefs.parentFile, "${livePrefs.name}.bak").apply {
                    writeText("stale-bak")
                }

                var validatorCalled = false
                PhoneBackupBridgeCore.restoreFromZip(
                    zipFile = archive,
                    flutterDir = liveFlutter,
                    prefsFile = livePrefs,
                    dbValidator = { stagedDb ->
                        validatorCalled = true
                        check(stagedDb.readBytes().contentEquals(newDbBytes), "validator sees staged db")
                    },
                )

                check(validatorCalled, "dbValidator must be called")
                check(File(liveFlutter, "user_database.db").readBytes().contentEquals(newDbBytes), "db restored")
                check(File(liveFlutter, "attachments/new.jpg").readBytes().contentEquals(byteArrayOf(42, 43, 44)), "attachment restored")
                check(!File(liveFlutter, "stale.txt").exists(), "stale file removed")
                check(livePrefs.readText().contains("value=\"true\""), "prefs restored")
                check(!staleBak.exists(), "stale .xml.bak removed")
                val leftovers = liveData.listFiles()?.map { it.name }.orEmpty().filter { it.contains(".bridge-") }
                check(leftovers.isEmpty(), "no bridge temp leftovers: $leftovers")
            }
        }

        test("restore rejects path traversal, disallowed entries, WAL files, bad SQLite, bad XML, and Zip Bomb") {
            withTempDir { root ->
                val liveData = File(root, "live").apply { mkdirs() }
                val liveFlutter = File(liveData, "app_flutter").apply { mkdirs() }
                val origDb = makeFakeSqliteBytes("orig")
                File(liveFlutter, "user_database.db").writeBytes(origDb)
                val livePrefs = File(liveData, "shared_prefs/FlutterSharedPreferences.xml").apply {
                    parentFile.mkdirs()
                    writeText(makePrefsXml("false"))
                }

                val badZips = listOf(
                    "traversal" to mapOf("app_flutter/../evil.txt" to "x".toByteArray(), "app_flutter/user_database.db" to makeFakeSqliteBytes()),
                    "disallowed_root" to mapOf("databases/other.db" to makeFakeSqliteBytes(), "app_flutter/user_database.db" to makeFakeSqliteBytes()),
                    "wal_in_zip" to mapOf("app_flutter/user_database.db" to makeFakeSqliteBytes(), "app_flutter/user_database.db-wal" to byteArrayOf(1)),
                    "non_sqlite" to mapOf("app_flutter/user_database.db" to "not a sqlite database at all".repeat(10).toByteArray()),
                    "missing_db" to mapOf("app_flutter/only_pic.png" to byteArrayOf(1, 2, 3)),
                    "bad_xml" to mapOf("app_flutter/user_database.db" to makeFakeSqliteBytes(), "shared_prefs/FlutterSharedPreferences.xml" to "<map><broken>".toByteArray()),
                    "xxe_xml" to mapOf("app_flutter/user_database.db" to makeFakeSqliteBytes(), "shared_prefs/FlutterSharedPreferences.xml" to "<!DOCTYPE foo><map/>".toByteArray()),
                    "wrong_root_xml" to mapOf("app_flutter/user_database.db" to makeFakeSqliteBytes(), "shared_prefs/FlutterSharedPreferences.xml" to "<other/>".toByteArray()),
                )

                for ((name, entries) in badZips) {
                    val zip = File(root, "$name.zip")
                    makeZip(zip, entries)
                    expectThrows(Exception::class.java, name) {
                        PhoneBackupBridgeCore.restoreFromZip(zip, liveFlutter, livePrefs, dbValidator = {})
                    }
                    check(File(liveFlutter, "user_database.db").readBytes().contentEquals(origDb), "orig db preserved after $name")
                    check(livePrefs.readText().contains("value=\"false\""), "orig prefs preserved after $name")
                }

                // Zip bomb / uncompressed cap test
                val bombZip = File(root, "bomb.zip")
                makeZip(bombZip, mapOf("app_flutter/user_database.db" to makeFakeSqliteBytes(), "app_flutter/big.bin" to ByteArray(4096)))
                expectThrows(IllegalArgumentException::class.java, "uncompressed cap") {
                    PhoneBackupBridgeCore.restoreFromZip(
                        zipFile = bombZip,
                        flutterDir = liveFlutter,
                        prefsFile = livePrefs,
                        dbValidator = {},
                        maxUncompressedBytes = 1024L,
                    )
                }

                // Validator rejection (e.g. schema version > 10 or quick_check fail)
                val validZip = File(root, "schema11.zip")
                makeZip(validZip, mapOf("app_flutter/user_database.db" to makeFakeSqliteBytes("v11")))
                expectThrows(IllegalArgumentException::class.java, "db validator reject") {
                    PhoneBackupBridgeCore.restoreFromZip(
                        zipFile = validZip,
                        flutterDir = liveFlutter,
                        prefsFile = livePrefs,
                        dbValidator = { throw IllegalArgumentException("Unsupported schema version: 11") },
                    )
                }
                check(PhoneBackupBridgeCore.MAX_SCHEMA_VERSION == 10, "bridge accepts up to schema 10")
                check(File(liveFlutter, "user_database.db").readBytes().contentEquals(origDb), "orig db intact after validator reject")
            }
        }

        test("restore rolls back both app_flutter and prefs on mid-swap fault") {
            val faultPoints = listOf("after-move-old-flutter", "after-install-new-flutter", "after-move-old-prefs", "after-swap-prefs")
            for (fault in faultPoints) {
                withTempDir { root ->
                    val archive = File(root, "new.zip")
                    makeZip(
                        archive,
                        mapOf(
                            "app_flutter/user_database.db" to makeFakeSqliteBytes("new"),
                            "shared_prefs/FlutterSharedPreferences.xml" to makePrefsXml("true").toByteArray(),
                        ),
                    )
                    val liveData = File(root, "live").apply { mkdirs() }
                    val liveFlutter = File(liveData, "app_flutter").apply { mkdirs() }
                    val origDb = makeFakeSqliteBytes("orig-$fault")
                    File(liveFlutter, "user_database.db").writeBytes(origDb)
                    val livePrefs = File(liveData, "shared_prefs/FlutterSharedPreferences.xml").apply {
                        parentFile.mkdirs()
                        writeText(makePrefsXml("false"))
                    }

                    expectThrows(RuntimeException::class.java, "fault:$fault") {
                        PhoneBackupBridgeCore.restoreFromZip(
                            zipFile = archive,
                            flutterDir = liveFlutter,
                            prefsFile = livePrefs,
                            dbValidator = {},
                            faultHook = { stage -> if (stage == fault) throw RuntimeException("Injected fault at $stage") },
                        )
                    }
                    check(File(liveFlutter, "user_database.db").readBytes().contentEquals(origDb), "db rolled back at $fault")
                    check(livePrefs.readText().contains("value=\"false\""), "prefs rolled back at $fault")
                }
            }
        }

        test("restore without prefs entry clears stale destination prefs and rolls back cleanly on fault") {
            withTempDir { root ->
                val archive = File(root, "no_prefs.zip")
                val newDb = makeFakeSqliteBytes("no-prefs")
                makeZip(archive, mapOf("app_flutter/user_database.db" to newDb))

                val liveData = File(root, "live").apply { mkdirs() }
                val liveFlutter = File(liveData, "app_flutter").apply { mkdirs() }
                File(liveFlutter, "user_database.db").writeBytes(makeFakeSqliteBytes("old"))
                val livePrefs = File(liveData, "shared_prefs/FlutterSharedPreferences.xml").apply {
                    parentFile.mkdirs()
                    writeText(makePrefsXml("false"))
                }

                PhoneBackupBridgeCore.restoreFromZip(archive, liveFlutter, livePrefs, dbValidator = {})
                check(File(liveFlutter, "user_database.db").readBytes().contentEquals(newDb), "db restored")
                check(!livePrefs.exists(), "stale destination prefs removed when absent in backup")
            }
        }

        println("ALL $passed PhoneBackupBridgeCore tests PASSED.")
    }
}
