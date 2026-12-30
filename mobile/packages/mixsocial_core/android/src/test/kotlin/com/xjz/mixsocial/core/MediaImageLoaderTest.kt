package com.xjz.mixsocial.core

import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CancellationException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaImageLoaderTest {
    private val bytes = byteArrayOf(1, 2, 3)
    private val opened = CopyOnWriteArrayList<Connection>()
    private var redirect: String? = null
    private val started = CountDownLatch(4)
    private val loader = MediaImageLoader(
        open = { url -> Connection(url).also { opened.add(it) } },
        normalize = { data, _ -> data },
    )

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

    private fun fetch(url: String, source: String = "xhs", id: String = "image"): LinkedBlockingQueue<Result<ByteArray>> {
        val replies = LinkedBlockingQueue<Result<ByteArray>>()
        loader.fetchImage(id, mapOf(
            "url" to url,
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
        val running = (1..4).map { fetch("https://xhscdn.com/block", id = "$it") }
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
        val running = (1..4).map { fetch("https://xhscdn.com/block", id = "$it") }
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
}
