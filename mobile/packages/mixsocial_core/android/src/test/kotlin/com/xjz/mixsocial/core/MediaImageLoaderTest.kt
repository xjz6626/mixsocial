package com.xjz.mixsocial.core

import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CancellationException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class MediaImageLoaderTest {
    @get:Rule val temp = TemporaryFolder()
    private var bytes = byteArrayOf(1, 2, 3)
    private val opened = CopyOnWriteArrayList<Connection>()
    private var redirect: String? = null
    private val started = CountDownLatch(4)
    private val loader by lazy {
        MediaImageLoader(
            cache = ImageDiskCache(temp.newFolder()),
            open = { url -> Connection(url).also { opened.add(it) } },
            normalize = { data, _ ->
                check(data.size == 3) { "Animation was normalized" }
                data
            },
        )
    }

    private inner class Connection(url: URL) : HttpURLConnection(url) {
        val disconnected = CountDownLatch(1)

        override fun connect() {}
        override fun usingProxy() = false
        override fun disconnect() = disconnected.countDown()
        override fun getResponseCode(): Int {
            if (url.path == "/block") {
                started.countDown()
                check(disconnected.await(5, TimeUnit.SECONDS))
            }
            return if (url.path == "/redirect") 302 else 200
        }

        override fun getHeaderField(name: String) = if (name == "Location") redirect else null
        override fun getContentLengthLong() = bytes.size.toLong()
        override fun getInputStream() = bytes.inputStream()
    }

    @After fun close() = loader.close()

    private fun fetch(url: String, source: String = "xhs", id: String = "image", size: Int = 2048): LinkedBlockingQueue<Result<ByteArray>> {
        val replies = LinkedBlockingQueue<Result<ByteArray>>()
        loader.fetchImage(id, mapOf(
            "url" to url,
            "maxDimension" to size,
            "source" to source,
            "headers" to mapOf(
                "Authorization" to "secret", "Cookie" to "session", "Referer" to "https://other.com",
                "User-Agent" to "untrusted", "Accept" to "*/*",
            ),
        )) { replies.add(it) }
        return replies
    }

    private fun LinkedBlockingQueue<Result<ByteArray>>.await() =
        checkNotNull(poll(5, TimeUnit.SECONDS)) { "Missing fetch reply" }

    @Test fun rejectsInvalidTransportAndWrongProviderBeforeOpening() {
        for (url in listOf(
            "http://img.xhscdn.com/a", "file:///a", "//xhscdn.com/a",
            "https://user@xhscdn.com/a", "https://@xhscdn.com/a",
            "https://xhscdn.com:/a", "https://xhscdn.com:80/a", "https://xhscdn.com:444/a",
            "https://xhscdn.com.evil.org/a", "https://evilxhscdn.com/a", "https://img.zhimg.com/a",
            "https://xhscdn.com/" + "a".repeat(8192),
        )) {
            assertTrue(url, fetch(url).await().exceptionOrNull() is IllegalArgumentException)
        }
        assertThrows(IllegalArgumentException::class.java) { fetch("https://xhscdn.com/a", "other") }
        assertTrue(opened.isEmpty())
    }

    @Test fun allowsProviderDomainsAndSetsOrigin() {
        for ((source, origin, domains) in listOf(
            Triple("xhs", "https://www.xiaohongshu.com/", listOf("xhscdn.com", "xiaohongshu.com")),
            Triple("tieba", "https://tieba.baidu.com/", listOf("baidu.com", "bdimg.com", "bdstatic.com", "bcebos.com")),
            Triple("zhihu", "https://www.zhihu.com/", listOf("zhimg.com", "zhihu.com")),
        )) {
            for (domain in domains) {
                for (host in listOf(domain, "IMG.$domain:443")) {
                    assertArrayEquals(bytes, fetch("https://$host/a", source).await().getOrThrow())
                    assertEquals(origin, opened.last().getRequestProperty("Referer"))
                }
            }
        }
    }

    @Test fun rejectsUnsafeRedirectsBeforeOpeningTarget() {
        for (target in listOf(
            "http://xhscdn.com/a", "//zhimg.com/a", "https://user@xhscdn.com/",
            "https://xhscdn.com:8080/a", "https://xhscdn.com.evil.org/",
        )) {
            redirect = target
            val count = opened.size
            assertTrue(fetch("https://xhscdn.com/redirect").await().exceptionOrNull() is IllegalArgumentException)
            assertEquals(count + 1, opened.size)
            assertEquals(0L, opened.last().disconnected.count)
        }
    }

    @Test fun rebuildsOnlySafeHeadersOnEachHop() {
        redirect = "https://img.xhscdn.com/photo"
        assertArrayEquals(bytes, fetch("https://xiaohongshu.com/redirect").await().getOrThrow())
        assertEquals(2, opened.size)
        for (http in opened) {
            assertFalse(http.instanceFollowRedirects)
            assertEquals(8000, http.connectTimeout)
            assertEquals(15000, http.readTimeout)
            assertEquals(setOf("Accept", "User-Agent", "Referer"), http.requestProperties.keys)
            assertEquals("mixsocial/0.3", http.getRequestProperty("User-Agent"))
            assertTrue(http.getRequestProperty("Accept").startsWith("image/"))
            assertEquals("https://www.xiaohongshu.com/", http.getRequestProperty("Referer"))
        }
    }

    @Test fun limitsRelativeRedirects() {
        redirect = "/redirect"
        assertTrue(fetch("https://xhscdn.com/redirect").await().isFailure)
        assertEquals(6, opened.size)
    }

    @Test fun cancelsQueuedAndRunningWorkAndAllowsIdReuse() {
        val running = (1..4).map { fetch("https://xhscdn.com/block?n=$it", id = "$it") }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        val queued = fetch("https://xhscdn.com/queued")
        loader.cancel("image")
        assertTrue(queued.await().exceptionOrNull() is CancellationException)
        loader.cancel("1")
        assertTrue(running.first().await().exceptionOrNull() is CancellationException)
        assertEquals(1, opened.count { it.disconnected.count == 0L })
        assertArrayEquals(bytes, fetch("https://xhscdn.com/replacement", id = "1").await().getOrThrow())
        assertFalse(opened.any { it.url.path == "/queued" })
    }

    @Test fun closeDisconnectsAllWorkersWithoutStartingQueuedDownloads() {
        val running = (1..4).map { fetch("https://xhscdn.com/block?n=$it", id = "$it") }
        assertTrue(started.await(5, TimeUnit.SECONDS))
        val waiting = fetch("https://xhscdn.com/queued")
        loader.close()
        for (reply in running) {
            assertTrue(reply.await().exceptionOrNull() is CancellationException)
        }
        assertTrue(waiting.await().exceptionOrNull() is CancellationException)
        assertTrue(opened.all { it.disconnected.count == 0L })
        assertFalse(opened.any { it.url.path == "/queued" })
    }

    @Test fun reusesSourceAcrossSizesAndNormalizedUrls() {
        val first = fetch("https://IMG.xhscdn.com:443/a#fragment", size = 480)
        val second = fetch("https://img.xhscdn.com/a", id = "second", size = 4096)
        assertArrayEquals(bytes, first.await().getOrThrow())
        assertArrayEquals(bytes, second.await().getOrThrow())
        assertEquals(1, opened.size)
        assertEquals(mapOf("bytes" to 3L, "fileCount" to 1L), loader.cache.stats())
    }

    private fun ImageDiskCache.read(key: String) = open(key)?.use { it.readBytes() }

    @Test fun diskSurvivesRestartAndEvictsLeastRecentlyRead() {
        val dir = temp.newFolder()
        val cache = ImageDiskCache(dir, 6)
        cache.write("a") { it.write(bytes) }.close()
        cache.write("b") { it.write(bytes) }.close()
        val restarted = ImageDiskCache(dir, 6)
        assertArrayEquals(bytes, restarted.read("a"))
        restarted.write("c") { it.write(bytes) }.close()
        assertEquals(null, restarted.read("b"))
        assertArrayEquals(bytes, restarted.read("a"))
        assertArrayEquals(bytes, restarted.read("c"))
        assertEquals(6L, restarted.stats()["bytes"])
        val before = restarted.generation
        restarted.clear()
        restarted.write("late", before) { it.write(bytes) }.close()
        assertEquals(0L, restarted.stats()["fileCount"])
        assertTrue(dir.listFiles()!!.isEmpty())
    }

    @Test fun rejectsInvalidDownloadAndAllowsFreshRetry() {
        bytes = byteArrayOf(0)
        assertTrue(fetch("https://xhscdn.com/retry").await().isFailure)
        assertEquals(0L, loader.cache.stats()["fileCount"])
        bytes = byteArrayOf(1, 2, 3)
        assertArrayEquals(bytes, fetch("https://xhscdn.com/retry").await().getOrThrow())
        assertEquals(2, opened.size)
    }

    @Test fun clearDuringWriteLeavesNoPartialFileOrStaleEntry() {
        val dir = temp.newFolder()
        val cache = ImageDiskCache(dir)
        val input = cache.write("image") {
            it.write(bytes)
            assertEquals(null, cache.open("image"))
            assertEquals(0L, cache.stats()["bytes"])
            cache.clear()
        }
        assertArrayEquals(bytes, input.use { it.readBytes() })
        assertTrue(dir.listFiles()!!.isEmpty())
        assertThrows(java.io.IOException::class.java) {
            cache.write("broken") {
                it.write(bytes)
                throw java.io.IOException("interrupted")
            }
        }
        assertTrue(dir.listFiles()!!.isEmpty())
    }

    @Test fun preservesAnimatedGifAndWebpWithoutNormalization() {
        val header = "GIF89a".toByteArray() + byteArrayOf(1, 0, 1, 0, 0, 0, 0)
        val frame = byteArrayOf(0x21, -7, 4, 0, 1, 0, 0, 0,
            0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x2c, 1, 0)
        assertFalse(isAnimatedImage(header + frame + 0x3b.toByte()))
        bytes = header + frame + frame + 0x3b.toByte()
        assertArrayEquals(bytes, fetch("https://xhscdn.com/a.gif").await().getOrThrow())
        val riff = "RIFF".toByteArray() + byteArrayOf(30, 0, 0, 0) + "WEBP".toByteArray()
        assertFalse(isAnimatedImage(riff + "VP8 ".toByteArray() + byteArrayOf(4, 0, 0, 0) + "ANIM".toByteArray()))
        bytes = riff + "VP8X".toByteArray() + byteArrayOf(1, 0, 0, 0, 2, 0) +
            "ANIM".toByteArray() + byteArrayOf(6, 0, 0, 0) + ByteArray(6)
        assertArrayEquals(bytes, fetch("https://xhscdn.com/a.webp").await().getOrThrow())
    }

    @Test fun readsExifInBothByteOrdersAndBoundsOffsets() {
        val header = byteArrayOf(-1, -40, -1, -32, 0, 2, -1, -31, 0, 30) + "Exif".toByteArray() + ByteArray(2)
        val little = header + byteArrayOf(73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0)
        val big = header + byteArrayOf(77, 77, 0, 42, 0, 0, 0, 8, 0, 1, 1, 18, 0, 3, 0, 0, 0, 1, 0, 7, 0, 0)
        assertEquals(6, jpegOrientation(little))
        assertEquals(7, jpegOrientation(big))
        for (length in little.indices) assertEquals(1, jpegOrientation(little.copyOf(length)))
        little[header.size + 7] = 127
        assertEquals(1, jpegOrientation(little))

        // Consecutive 0xFF fill bytes and standalone 0-length markers before EXIF APP1.
        val padded = byteArrayOf(
            -1, -40, // SOI
            -1, 1, // TEM (standalone)
            -1, -1, -48, // padded RST0 (standalone)
            -1, -1, -31, 0, 30, // 0xFF 0xFF 0xE1 APP1
        ) + "Exif".toByteArray() + ByteArray(2) +
            byteArrayOf(73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 8, 0, 0, 0)
        assertEquals(8, jpegOrientation(padded))
    }

    @Test fun releasesDecodeSlotsAndRepliesOnOutOfMemoryAndRejectedDecode() {
        val normalizeCalls = AtomicInteger()
        val oomLoader = MediaImageLoader(
            cache = ImageDiskCache(temp.newFolder()),
            open = { url -> Connection(url) },
            normalize = { data, _ ->
                if (normalizeCalls.incrementAndGet() <= 3) throw OutOfMemoryError("decode oom")
                data
            },
        )
        try {
            // Exceeds the 2 decodeSlots permits to verify OOM releases slots and clears active[id].
            repeat(3) {
                val replies = LinkedBlockingQueue<Result<ByteArray>>()
                oomLoader.fetchImage("oom", mapOf("url" to "https://xhscdn.com/oom", "source" to "xhs")) {
                    replies.add(it)
                }
                assertTrue(replies.await().exceptionOrNull() is OutOfMemoryError)
            }
            val recovered = LinkedBlockingQueue<Result<ByteArray>>()
            oomLoader.fetchImage("oom", mapOf("url" to "https://xhscdn.com/oom", "source" to "xhs")) {
                recovered.add(it)
            }
            assertArrayEquals(bytes, recovered.await().getOrThrow())
        } finally {
            oomLoader.close()
        }

        val backing = Executors.newSingleThreadExecutor()
        val executeCalls = AtomicInteger()
        val rejectingDecoders = object : ExecutorService by backing {
            override fun execute(command: Runnable) {
                if (executeCalls.incrementAndGet() <= 3) throw RejectedExecutionException("busy")
                backing.execute(command)
            }
        }
        val rejectLoader = MediaImageLoader(
            cache = ImageDiskCache(temp.newFolder()),
            open = { url -> Connection(url) },
            normalize = { data, _ -> data },
            decoders = rejectingDecoders,
        )
        try {
            // Exceeds the 2 decodeSlots permits to verify RejectedExecutionException releases slots.
            repeat(3) {
                val replies = LinkedBlockingQueue<Result<ByteArray>>()
                rejectLoader.fetchImage("rej", mapOf("url" to "https://xhscdn.com/rej", "source" to "xhs")) {
                    replies.add(it)
                }
                assertTrue(replies.await().exceptionOrNull() is RejectedExecutionException)
            }
            val recovered = LinkedBlockingQueue<Result<ByteArray>>()
            rejectLoader.fetchImage("rej", mapOf("url" to "https://xhscdn.com/rej", "source" to "xhs")) {
                recovered.add(it)
            }
            assertArrayEquals(bytes, recovered.await().getOrThrow())
        } finally {
            rejectLoader.close()
        }
    }

    @Test fun boundsSampledPixelsAndReleasesPermits() {
        for (size in listOf(8192, 65536, Int.MAX_VALUE)) {
            val sample = DecodeBudget.sampleSize(size, size, 4096, true)
            val edge = (size.toLong() + sample - 1) / sample
            assertTrue(edge * edge * 8 <= DecodeBudget.LIMIT)
        }
        assertThrows(IllegalArgumentException::class.java) {
            DecodeBudget.withBytes(8192L * 8192 * 4) { error("over budget") }
        }
        assertThrows(IllegalStateException::class.java) {
            DecodeBudget.withBytes(DecodeBudget.LIMIT) { error("decode failed") }
        }
        assertEquals(1, DecodeBudget.withBytes(DecodeBudget.LIMIT) { 1 })
    }
}
