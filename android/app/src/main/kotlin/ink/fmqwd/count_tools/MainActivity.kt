package com.seniorious66.counttools

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Build
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.roundToInt

class MainActivity: FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var exportBytes: ByteArray? = null
    private val maxBytes = 128 * 1024 * 1024
    private val maxPosterInputBytes = 32 * 1024 * 1024

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)

        MethodChannel(engine.dartExecutor.binaryMessenger, "com.seniorious66.counttools/backup").setMethodCallHandler { call, result ->
            if (call.method != "exportBackup" && call.method != "exportCsv" && call.method != "exportTables" && call.method != "importBackup") {
                result.notImplemented()
            } else if (pending != null) {
                result.error("busy", "文件选择正在进行", null)
            } else {
                val intent: Intent
                val request: Int
                if (call.method == "exportBackup" || call.method == "exportCsv" || call.method == "exportTables") {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null || bytes.size > maxBytes) {
                        result.error("invalid", "导出数据无效", null)
                        return@setMethodCallHandler
                    }
                    exportBytes = bytes
                    intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = when (call.method) { "exportCsv" -> "text/csv"; "exportTables" -> "application/zip"; else -> "application/octet-stream" }
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "Cheki.chekibackup")
                    }
                    request = 661
                } else {
                    intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    request = 662
                }
                pending = result
                try { startActivityForResult(intent, request) }
                catch (e: Exception) { pending = null; exportBytes = null; result.error("picker", "无法打开文件选择器", null) }
            }
        }

        MethodChannel(engine.dartExecutor.binaryMessenger, "com.seniorious66.counttools/media").setMethodCallHandler { call, result ->
            when (call.method) {
                "pickPosterImage" -> {
                    if (pending != null) {
                        result.error("busy", "图片选择正在进行", null)
                    } else {
                        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                                type = "image/*"
                            }
                        } else {
                            Intent(Intent.ACTION_PICK, MediaStore.Images.Media.EXTERNAL_CONTENT_URI).apply {
                                type = "image/*"
                            }
                        }
                        pending = result
                        try { startActivityForResult(intent, 663) }
                        catch (e: Exception) { pending = null; result.error("picker", "无法打开相册", null) }
                    }
                }
                "beginParseKeepAlive" -> {
                    try {
                        PosterParseForegroundService.start(applicationContext)
                    } catch (_: Throwable) {
                        // Best-effort; never fail parsing if OEM restricts foreground start.
                    }
                    result.success(true)
                }
                "endParseKeepAlive" -> {
                    try {
                        PosterParseForegroundService.stop(applicationContext)
                    } catch (_: Throwable) {
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(engine.dartExecutor.binaryMessenger, "com.seniorious66.counttools/nas_archive").setMethodCallHandler { call, result ->
            when (call.method) {
                "scheduleTuesdayArchive" -> {
                    try {
                        val nextAt = PosterArchiveScheduler.scheduleNextTuesday(applicationContext)
                        result.success(nextAt)
                    } catch (e: Exception) {
                        result.error("schedule", e.message ?: "无法注册周二归档任务", null)
                    }
                }
                "cancelTuesdayArchive" -> {
                    try {
                        PosterArchiveScheduler.cancel(applicationContext)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("cancel", e.message ?: "无法取消周二归档任务", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 661 && requestCode != 662 && requestCode != 663) return
        val result = pending ?: return
        val bytes = exportBytes
        val uri = data?.data
        // Keep pending until IO finishes, so a second call cannot overwrite the first.
        if (resultCode != Activity.RESULT_OK || uri == null) {
            pending = null; exportBytes = null
            result.success(if (requestCode == 661) false else null)
            return
        }
        Thread {
            try {
                when (requestCode) {
                    661 -> {
                        contentResolver.openOutputStream(uri, "w").use { output ->
                            if (output == null || bytes == null) throw IllegalStateException()
                            output.write(bytes); output.flush()
                        }
                        runOnUiThread { pending = null; exportBytes = null; result.success(true) }
                    }
                    662 -> {
                        val output = ByteArrayOutputStream()
                        contentResolver.openInputStream(uri).use { input ->
                            if (input == null) throw IllegalStateException()
                            val buffer = ByteArray(65536)
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                if (output.size() + n > maxBytes) throw IllegalStateException()
                                output.write(buffer, 0, n)
                            }
                        }
                        runOnUiThread { pending = null; result.success(output.toByteArray()) }
                    }
                    663 -> {
                        val raw = ByteArrayOutputStream()
                        contentResolver.openInputStream(uri).use { input ->
                            if (input == null) throw IllegalStateException()
                            val buffer = ByteArray(65536)
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                if (raw.size() + n > maxPosterInputBytes) throw IllegalStateException("图片超过 32MB 限制")
                                raw.write(buffer, 0, n)
                            }
                        }
                        val encoded = encodeDualPosterJpeg(raw.toByteArray())
                        runOnUiThread { pending = null; result.success(encoded) }
                    }
                }
            } catch (e: Exception) {
                val msg = if (requestCode == 663) "图片读取或压缩失败：${e.message ?: "请更换图片重试"}" else "文件读写失败，请保留原文件重试"
                runOnUiThread { pending = null; exportBytes = null; result.error("file", msg, null) }
            }
        }.start()
    }

    private fun encodeDualPosterJpeg(rawBytes: ByteArray): Map<String, Any> {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
            throw IllegalArgumentException("不是有效的图片文件")
        }

        // Preserve up to 2560px max edge for crisp tiny-text Vision LLM OCR!
        val maxEdge = 2560
        var sampleSize = 1
        val longest = max(bounds.outWidth, bounds.outHeight)
        while (longest / (sampleSize * 2) >= maxEdge) {
            sampleSize *= 2
        }
        val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
        var bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
            ?: throw IllegalStateException("图片解码失败")

        bitmap = applyExifOrientation(bitmap, rawBytes)

        val hiRes = scaleBitmap(bitmap, maxEdge)
        // Dedicated 1600px JPEG for fast Vision LLM inference (sharp tiny text, ~3-4x faster prefill).
        val llmBmp = scaleBitmap(hiRes, 1600)
        val thumb = scaleBitmap(hiRes, 480)

        val hiBytes = compressJpeg(hiRes, 90)
        val llmBytes = compressJpeg(llmBmp, 85)
        val thumbBytes = compressJpeg(thumb, 82)
        val width = hiRes.width
        val height = hiRes.height

        if (thumb !== hiRes && thumb !== llmBmp) thumb.recycle()
        if (llmBmp !== hiRes) llmBmp.recycle()
        if (hiRes !== bitmap) hiRes.recycle()
        bitmap.recycle()

        return mapOf(
            "originalBytes" to hiBytes,
            "llmBytes" to llmBytes,
            "thumbBytes" to thumbBytes,
            "width" to width,
            "height" to height,
        )
    }

    private fun applyExifOrientation(src: Bitmap, rawBytes: ByteArray): Bitmap {
        val orientation = try {
            ExifInterface(ByteArrayInputStream(rawBytes)).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (_: Throwable) {
            ExifInterface.ORIENTATION_NORMAL
        }
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
            else -> return src
        }
        val rotated = Bitmap.createBitmap(src, 0, 0, src.width, src.height, matrix, true)
        if (rotated !== src) src.recycle()
        return rotated
    }

    private fun scaleBitmap(src: Bitmap, maxEdge: Int): Bitmap {
        val longest = max(src.width, src.height)
        if (longest <= maxEdge) return src
        val ratio = maxEdge.toDouble() / longest.toDouble()
        val w = (src.width * ratio).roundToInt().coerceAtLeast(1)
        val h = (src.height * ratio).roundToInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(src, w, h, true)
    }

    private fun compressJpeg(bmp: Bitmap, quality: Int): ByteArray {
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.JPEG, quality, out)
        return out.toByteArray()
    }
}
