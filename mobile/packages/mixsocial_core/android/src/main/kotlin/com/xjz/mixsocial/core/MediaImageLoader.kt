package com.xjz.mixsocial.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.util.concurrent.CancellationException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

private enum class MediaPolicy(val origin: String, vararg val domains: String) {
    XHS("https://www.xiaohongshu.com/", "xhscdn.com", "xiaohongshu.com"),
    TIEBA("https://tieba.baidu.com/", "baidu.com", "bdimg.com", "bdstatic.com", "bcebos.com"),
    ZHIHU("https://www.zhihu.com/", "zhimg.com", "zhihu.com");

    fun validate(uri: URI): URL {
        val host = requireNotNull(uri.host) { "无效的媒体地址" }.lowercase()
        require(
            uri.scheme.equals("https", ignoreCase = true) &&
                uri.rawUserInfo == null &&
                (uri.rawAuthority == uri.host || uri.rawAuthority == "${uri.host}:443") &&
                uri.toString().length <= 8192 &&
                domains.any { host == it || host.endsWith(".$it") }
        ) { "不支持的媒体地址" }
        return uri.toURL()
    }
}

internal class MediaImageLoader(
    private val open: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
    private val normalize: (ByteArray, Int) -> ByteArray = ::normalizeImage,
) {
    private val mediaExecutor = ThreadPoolExecutor(
        4, 4, 0L, TimeUnit.MILLISECONDS, LinkedBlockingQueue(),
    )
    private val active = ConcurrentHashMap<String, Request>()

    // Fetch, cancel and close are dispatched serially by the plugin's main thread.
    fun fetchImage(id: String, arguments: Map<*, *>, reply: (Result<ByteArray>) -> Unit) {
        require(id.isNotBlank()) { "Missing requestId" }
        val policy = when (arguments["source"]) {
            "xhs" -> MediaPolicy.XHS
            "tieba" -> MediaPolicy.TIEBA
            "zhihu" -> MediaPolicy.ZHIHU
            else -> throw IllegalArgumentException("无效的媒体来源")
        }
        val url = requireNotNull(arguments["url"] as? String) { "无效的媒体地址" }
        val maxDimension = ((arguments["maxDimension"] as? Number)?.toInt() ?: 2048)
            .coerceIn(256, 4096)
        val request = Request(id, policy, url, maxDimension, reply)
        require(active.putIfAbsent(id, request) == null) { "Duplicate requestId" }
        mediaExecutor.execute(request)
    }

    fun cancel(id: String) {
        active.remove(id)?.cancel()
    }

    fun close() {
        // Disconnecting a running request frees a worker immediately.
        mediaExecutor.queue.clear()
        active.keys.forEach(::cancel)
        mediaExecutor.shutdownNow()
    }

    private inner class Request(
        val id: String,
        val policy: MediaPolicy,
        val url: String,
        val maxDimension: Int,
        val reply: (Result<ByteArray>) -> Unit,
    ) : Runnable {
        private val connection = AtomicReference<HttpURLConnection?>()

        // Map membership is the cancellation flag. Only the remover can reply.
        private fun checkActive() {
            if (active[id] !== this) throw CancellationException("Image fetch cancelled")
        }

        fun cancel() {
            mediaExecutor.remove(this)
            connection.getAndSet(null)?.disconnect()
            reply(Result.failure(CancellationException("Image fetch cancelled")))
        }

        override fun run() {
            val outcome = try {
                checkActive()
                val bytes = download()
                checkActive()
                Result.success(normalize(bytes, maxDimension))
            } catch (error: Exception) {
                Result.failure(error)
            }
            if (active.remove(id, this)) reply(outcome)
        }

        private fun download(): ByteArray {
            var current = URI.create(url)
            repeat(6) { redirectCount ->
                checkActive()
                val http = open(policy.validate(current))
                connection.set(http)
                try {
                    checkActive()
                    http.instanceFollowRedirects = false
                    http.connectTimeout = 8_000
                    http.readTimeout = 15_000
                    // Rebuild all headers from the provider policy on every hop.
                    http.setRequestProperty("User-Agent", "mixsocial/0.3")
                    http.setRequestProperty("Accept", "image/png,image/jpeg,image/webp,image/gif;q=0.9,*/*;q=0.1")
                    http.setRequestProperty("Referer", policy.origin)
                    checkActive()
                    val status = http.responseCode
                    checkActive()
                    if (status in 300..399) {
                        check(redirectCount < 5) { "媒体重定向次数过多" }
                        val location = http.getHeaderField("Location")
                            ?: error("媒体重定向缺少地址（HTTP $status）")
                        current = current.resolve(location)
                        return@repeat
                    }
                    check(status in 200..299) { "媒体服务器返回 HTTP $status" }
                    val length = http.contentLengthLong
                    check(length <= MAX_IMAGE_BYTES) { "媒体文件超过 25 MB" }
                    http.inputStream.use { input ->
                        val output = ByteArrayOutputStream(if (length > 0) length.toInt() else 64 * 1024)
                        val buffer = ByteArray(32 * 1024)
                        while (true) {
                            checkActive()
                            val read = input.read(buffer)
                            if (read < 0) break
                            check(output.size() + read <= MAX_IMAGE_BYTES) { "媒体文件超过 25 MB" }
                            output.write(buffer, 0, read)
                        }
                        check(output.size() > 0) { "媒体服务器返回了空文件" }
                        return output.toByteArray()
                    }
                } finally {
                    connection.getAndSet(null)?.disconnect()
                }
            }
            error("媒体重定向失败")
        }
    }

    private companion object {
        const val MAX_IMAGE_BYTES = 25 * 1024 * 1024
    }
}

private fun normalizeImage(source: ByteArray, maxDimension: Int): ByteArray {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(source, 0, source.size, bounds)
    if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
        error("Android 无法解码该图片")
    }

    // Do not JPEG-encode an already suitable JPEG/PNG/WebP a second time.
    // This matters for small text and line art in feed covers.
    if (maxOf(bounds.outWidth, bounds.outHeight) <= maxDimension &&
        bounds.outMimeType in setOf("image/jpeg", "image/png", "image/webp", "image/gif")
    ) return source

    var sampleSize = 1
    while (bounds.outWidth / sampleSize > maxDimension * 2 ||
        bounds.outHeight / sampleSize > maxDimension * 2
    ) {
        sampleSize *= 2
    }
    val options = BitmapFactory.Options().apply {
        inSampleSize = sampleSize
        inPreferredConfig = Bitmap.Config.ARGB_8888
    }
    var bitmap = BitmapFactory.decodeByteArray(source, 0, source.size, options)
        ?: error("Android 无法解码该图片")
    try {
        val longest = maxOf(bitmap.width, bitmap.height)
        if (longest > maxDimension) {
            val scale = maxDimension.toFloat() / longest.toFloat()
            val scaled = Bitmap.createScaledBitmap(
                bitmap,
                (bitmap.width * scale).toInt().coerceAtLeast(1),
                (bitmap.height * scale).toInt().coerceAtLeast(1),
                true,
            )
            if (scaled !== bitmap) {
                bitmap.recycle()
                bitmap = scaled
            }
        }
        val output = ByteArrayOutputStream()
        val format = if (bitmap.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
        val quality = if (format == Bitmap.CompressFormat.JPEG) 92 else 100
        check(bitmap.compress(format, quality, output)) { "Android 无法转换该图片" }
        return output.toByteArray()
    } finally {
        bitmap.recycle()
    }
}
