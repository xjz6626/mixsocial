package com.xjz.mixsocial.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.File
import java.io.FileInputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.CancellationException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.Semaphore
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

private const val MAX_IMAGE_BYTES = 25 * 1024 * 1024

internal class ImageDiskCache(
    private val directory: File,
    private val limit: Long = 256L * 1024 * 1024,
) {
    @Volatile var generation = 0L
        private set
    private var lastAccess = 0L
    private val pending = mutableSetOf<File>()
    private val entries = linkedMapOf<File, Long>()
    private var indexed = false
    private var total = 0L

    // Restore LRU order on first use. Refresh on stats to account for files
    // reclaimed by Android without rescanning the directory on every insert.
    private fun index(refresh: Boolean = false) {
        if (indexed && !refresh) return
        entries.clear()
        total = 0
        val files = files().map { it to it.lastModified() }.sortedBy { it.second }
        for ((file, time) in files) {
            if (file.name.endsWith(".tmp")) {
                check(file.delete())
                continue
            }
            lastAccess = maxOf(lastAccess, time)
            val size = file.length()
            entries[file] = size
            total += size
        }
        trim()
        indexed = true
    }

    private fun touch(file: File) {
        lastAccess = maxOf(lastAccess + 1, System.currentTimeMillis())
        check(file.setLastModified(lastAccess)) { "无法更新图片缓存时间" }
        val size = file.length()
        total += size - (entries.remove(file) ?: 0L)
        entries[file] = size
    }

    private fun files(): List<File> {
        if (!directory.exists()) return emptyList()
        return checkNotNull(directory.listFiles()).filter { it.isFile && it !in pending }
    }

    @Synchronized fun open(key: String): FileInputStream? {
        index()
        val file = File(directory, key)
        if (!file.isFile || file.length() !in 1L..MAX_IMAGE_BYTES.toLong()) {
            remove(key)
            return null
        }
        touch(file)
        return file.inputStream()
    }

    // Never hold the directory lock across network I/O. Open the result before
    // releasing it so eviction or clear can unlink it while a reader is active.
    fun write(key: String, version: Long = generation, download: (OutputStream) -> Unit): FileInputStream {
        val temp = synchronized(this) {
            index()
            check(directory.isDirectory || directory.mkdirs()) { "无法创建图片缓存" }
            File.createTempFile("image-", ".tmp", directory).also { pending.add(it) }
        }
        try {
            temp.outputStream().use(download)
            synchronized(this) {
                if (version != generation || temp.length() > limit) return temp.inputStream()
                val target = File(directory, key)
                check(temp.renameTo(target)) { "无法提交图片缓存" }
                touch(target)
                trim()
                return target.inputStream()
            }
        } finally {
            synchronized(this) {
                pending.remove(temp)
                if (temp.exists()) check(temp.delete())
            }
        }
    }

    private fun trim() {
        while (total > limit) remove(entries.keys.first().name)
    }

    @Synchronized fun remove(key: String, version: Long = generation) {
        if (generation != version) return
        val file = File(directory, key)
        if (file.exists()) check(file.delete())
        total -= entries.remove(file) ?: 0L
    }

    @Synchronized fun stats(): Map<String, Long> {
        index(refresh = true)
        return mapOf("bytes" to total, "fileCount" to entries.size.toLong())
    }

    @Synchronized fun clear() {
        generation++
        indexed = false
        files().forEach { check(it.delete()) }
        entries.clear()
        total = 0
    }
}

internal class MediaImageLoader(
    val cache: ImageDiskCache,
    private val open: (URL) -> HttpURLConnection = { it.openConnection() as HttpURLConnection },
    private val normalize: (ByteArray, Int) -> ByteArray = ::normalizeImage,
    private val decoders: ExecutorService = Executors.newFixedThreadPool(2),
) {
    private val mediaExecutor = ThreadPoolExecutor(
        4, 4, 0L, TimeUnit.MILLISECONDS, LinkedBlockingQueue(),
    )
    // Bound encoded buffers waiting for a decoder, even on a burst of disk hits.
    private val decodeSlots = Semaphore(2, true)
    private val locks = Array(256) { Any() }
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
        try {
            mediaExecutor.execute(request)
        } catch (error: Throwable) {
            active.remove(id, request)
            throw error
        }
    }

    fun cancel(id: String) {
        active.remove(id)?.cancel()
    }

    fun close() {
        // Disconnecting a running request frees a worker immediately.
        mediaExecutor.queue.clear()
        active.keys.forEach(::cancel)
        mediaExecutor.shutdownNow()
        decoders.shutdownNow()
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

        private val version = cache.generation

        override fun run() {
            try {
                checkActive()
                val uri = URI.create(url)
                policy.validate(uri)
                val normalized = "https://${uri.host.lowercase()}${uri.rawPath.ifEmpty { "/" }}" +
                    (uri.rawQuery?.let { "?$it" } ?: "")
                val digest = MessageDigest.getInstance("SHA-256")
                    .digest("${policy.name.lowercase()}:$normalized".toByteArray())
                val key = digest.joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }
                // Serialize disk misses for the same URL across decode sizes.
                val input = synchronized(locks[digest[0].toInt() and 255]) {
                    checkActive()
                    cache.open(key) ?: cache.write(key, version, ::download)
                }
                input.use {
                    decodeSlots.acquire()
                    var handedOff = false
                    try {
                        checkActive()
                        // Read directly into one exact-sized encoded buffer.
                        val data = ByteArray(it.channel.size().toInt())
                        DataInputStream(it).readFully(data)
                        decoders.execute { decode(key, data) }
                        handedOff = true
                    } finally {
                        if (!handedOff) decodeSlots.release()
                    }
                }
            } catch (error: Throwable) {
                if (error is ThreadDeath) throw error
                finish(Result.failure(error))
            }
        }

        private fun decode(key: String, bytes: ByteArray) {
            val result = try {
                checkActive()
                val image = when {
                    isAnimatedImage(bytes) -> bytes
                    else -> try {
                        normalize(bytes, maxDimension)
                    } catch (error: IllegalStateException) {
                        cache.remove(key, version)
                        throw error
                    }
                }
                Result.success(image)
            } catch (error: Throwable) {
                if (error is ThreadDeath) throw error
                Result.failure(error)
            } finally {
                decodeSlots.release()
            }
            finish(result)
        }

        private fun finish(outcome: Result<ByteArray>) {
            if (active.remove(id, this)) reply(outcome)
        }

        private fun download(output: OutputStream) {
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
                        var total = 0
                        val buffer = ByteArray(32 * 1024)
                        while (true) {
                            checkActive()
                            val read = input.read(buffer)
                            if (read < 0) break
                            total += read
                            check(total <= MAX_IMAGE_BYTES) { "媒体文件超过 25 MB" }
                            output.write(buffer, 0, read)
                        }
                        check(total > 0) { "媒体服务器返回了空文件" }
                        check(length < 0 || total.toLong() == length) { "媒体文件长度不匹配" }
                        checkActive()
                        return
                    }
                } finally {
                    connection.getAndSet(null)?.disconnect()
                }
            }
            error("媒体重定向失败")
        }
    }
}

private fun ByteArray.u8(index: Int) = this[index].toInt() and 255

internal fun isAnimatedImage(data: ByteArray): Boolean {
    if (data.size < 13) return false
    val header = String(data, 0, 6, Charsets.US_ASCII)
    if (header.startsWith("RIFF") && String(data, 8, 4, Charsets.US_ASCII) == "WEBP") {
        val buffer = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        var pos = 12
        while (pos <= data.size - 8) {
            val size = buffer.getInt(pos + 4)
            if (size !in 0..data.size - pos - 8) return false
            if (buffer.getInt(pos) == 0x4d494e41) return true // ANIM
            pos += 8 + size + (size and 1)
        }
        return false
    }
    if (header != "GIF87a" && header != "GIF89a") return false
    fun palette(flags: Int) = if (flags and 128 == 0) 0 else 6 shl (flags and 7)
    var pos = 13 + palette(data.u8(10))
    var frames = 0
    while (pos < data.size) {
        when (data.u8(pos)) {
            0x21 -> pos += 2 // extension + label
            0x2c -> {
                if (pos + 10 >= data.size) return false
                if (++frames == 2) return true
                pos += 11 + palette(data.u8(pos + 9)) // descriptor, table, LZW code size
            }
            else -> return false
        }
        // Skip length-prefixed blocks. Pixel data can itself contain 0x2c.
        while (pos < data.size) {
            val size = data.u8(pos++)
            if (size == 0) break
            pos += size
        }
    }
    return false
}

internal fun jpegOrientation(data: ByteArray): Int {
    if (data.size < 4 || data.u8(0) != 0xff || data.u8(1) != 0xd8) return 1
    var pos = 2
    while (pos < data.size) {
        if (data.u8(pos) != 0xff) return 1
        while (pos < data.size && data.u8(pos) == 0xff) pos++
        if (pos >= data.size) return 1
        val marker = data.u8(pos++)
        if (marker == 0x00 || marker == 0xda || marker == 0xd9) return 1
        if (marker == 0x01 || marker in 0xd0..0xd8) continue
        if (pos + 2 > data.size) return 1
        val length = data.u8(pos) * 256 + data.u8(pos + 1)
        val end = pos + length
        if (length < 2 || end > data.size) return 1
        if (marker == 0xe1 && length >= 16 && String(data, pos + 2, 6, Charsets.US_ASCII) == "Exif\u0000\u0000") {
            val start = pos + 8
            val tiff = ByteBuffer.wrap(data, start, end - start).slice()
            when (tiff.getShort(0).toInt()) {
                0x4949 -> tiff.order(ByteOrder.LITTLE_ENDIAN)
                0x4d4d -> tiff.order(ByteOrder.BIG_ENDIAN)
                else -> return 1
            }
            if (tiff.getShort(2).toInt() != 42) return 1
            val directory = tiff.getInt(4)
            if (directory !in 8..tiff.limit() - 2) return 1
            val count = tiff.getShort(directory).toInt() and 65535
            var entry = directory + 2
            repeat(count) {
                if (entry > tiff.limit() - 12) return 1
                if (tiff.getShort(entry).toInt() == 0x112 &&
                    tiff.getShort(entry + 2).toInt() == 3 && tiff.getInt(entry + 4) == 1
                ) return tiff.getShort(entry + 8).toInt().takeIf { it in 1..8 } ?: 1
                entry += 12
            }
        }
        pos = end
    }
    return 1
}

internal object DecodeBudget {
    const val LIMIT = 64L * 1024 * 1024
    private val permits = Semaphore(LIMIT.toInt(), true)

    fun sampleSize(width: Int, height: Int, maxDimension: Int, rotate: Boolean): Int {
        var sample = 1
        while (true) {
            val w = (width.toLong() + sample - 1) / sample
            val h = (height.toLong() + sample - 1) / sample
            val edge = maxOf(w, h)
            // A transformed result coexists with the sampled input. Check edge
            // before multiplying dimensions from an untrusted image header.
            if (edge <= 2L * maxDimension && cost(w, h, maxDimension, rotate) <= LIMIT) return sample
            sample *= 2
        }
    }

    fun cost(w: Long, h: Long, maxDimension: Int, rotate: Boolean): Long {
        val input = w * h * 4L
        return if (rotate || maxOf(w, h) > maxDimension) input * 2 else input
    }

    fun <T> withBytes(bytes: Long, block: () -> T): T {
        require(bytes in 1..LIMIT)
        permits.acquire(bytes.toInt())
        try {
            return block()
        } finally {
            permits.release(bytes.toInt())
        }
    }
}

private fun normalizeImage(source: ByteArray, maxDimension: Int): ByteArray {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(source, 0, source.size, bounds)
    val width = bounds.outWidth
    val height = bounds.outHeight
    check(width > 0 && height > 0) { "Android 无法解码该图片" }
    if (maxOf(width, height) <= maxDimension &&
        bounds.outMimeType in setOf("image/jpeg", "image/png", "image/webp", "image/gif")
    ) return source

    val orientation = jpegOrientation(source)
    val sample = DecodeBudget.sampleSize(width, height, maxDimension, orientation != 1)
    val bytes = DecodeBudget.cost(
        (width.toLong() + sample - 1) / sample,
        (height.toLong() + sample - 1) / sample,
        maxDimension, orientation != 1,
    )
    return DecodeBudget.withBytes(bytes) {
        val options = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        var bitmap = BitmapFactory.decodeByteArray(source, 0, source.size, options)
            ?: error("Android 无法解码该图片")
        try {
            val matrix = Matrix().apply {
                when (orientation) {
                    2 -> setScale(-1f, 1f)
                    3 -> setRotate(180f)
                    4 -> setScale(1f, -1f)
                    5, 7 -> {
                        setRotate(if (orientation == 5) 90f else -90f)
                        postScale(-1f, 1f)
                    }
                    6 -> setRotate(90f)
                    8 -> setRotate(-90f)
                }
                val scale = maxDimension.toFloat() / maxOf(bitmap.width, bitmap.height)
                if (scale < 1f) postScale(scale, scale)
            }
            if (!matrix.isIdentity) {
                val scaled = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
                if (scaled !== bitmap) bitmap.recycle()
                bitmap = scaled
            }
            val output = ByteArrayOutputStream()
            val format = if (bitmap.hasAlpha()) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
            check(bitmap.compress(format, 92, output)) { "Android 无法转换该图片" }
            output.toByteArray()
        } finally {
            bitmap.recycle()
        }
    }
}
