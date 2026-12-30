package com.xjz.mixsocial.core

import android.os.Handler
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebStorage
import com.xjz.mixsocial.go.mobilecore.Mobilecore
import com.xjz.mixsocial.go.mobilecore.Tieba
import com.xjz.mixsocial.go.mobilecore.Zhihu
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

class MixsocialCorePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var executor: ExecutorService
    private lateinit var images: MediaImageLoader
    private var attached = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private var tieba: Tieba? = null
    private var zhihu: Zhihu? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        executor = Executors.newCachedThreadPool()
        images = MediaImageLoader(ImageDiskCache(binding.applicationContext.cacheDir.resolve("mixsocial_images")))
        attached = true
        channel = MethodChannel(binding.binaryMessenger, "mixsocial/core")
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        // Flutter delivers lifecycle events and method calls on the main thread.
        // Workers capture their own engine's cores and never mutate plugin fields.
        if (!attached) {
            result.error("CANCELLED", "Plugin detached", null)
            return
        }
        try {
            when (call.method) {
                "tieba.configure" -> {
                    val args = arguments(call)
                    val config = JSONObject()
                        .put("forums", JSONArray(args["forums"] as? List<*> ?: emptyList<Any>()))
                        .put("timeout", args["timeout"] ?: "45s")
                    val next = Mobilecore.newTieba(config.toString())
                    tieba?.close()
                    tieba = next
                }
                "zhihu.configure" -> {
                    val args = arguments(call)
                    val config = JSONObject()
                        .put("timeout", args["timeout"] ?: "45s")
                        .put("pageSize", args["pageSize"] ?: 10)
                    val next = Mobilecore.newZhihu(config.toString())
                    zhihu?.close()
                    zhihu = next
                }
                "zhihu.webCookieHeader" -> return readZhihuWebCookieHeader(result)
                "zhihu.restoreWebCookies" -> return restoreZhihuWebCookies(
                    arguments(call)["credential"]?.toString().orEmpty(),
                    result,
                )
                "web.clearSession" -> return clearWebSession(arguments(call)["source"] as String, result)
                "tieba.clearCredential" -> requireNotNull(tieba).clearCredential()
                "zhihu.clearCredential" -> requireNotNull(zhihu).clearCredential()
                "media.cancel" -> images.cancel(arguments(call)["requestId"] as String)
                "tieba.cancel" -> tieba?.cancel(arguments(call)["requestId"] as String)
                "zhihu.cancel" -> zhihu?.cancel(arguments(call)["requestId"] as String)
                else -> return dispatch(call, result)
            }
            result.success(null)
        } catch (error: Exception) {
            result.error(errorCode(error), error.message, null)
        }
    }

    // WebView shares a cookie store across providers. Expire host and parent
    // domain cookies and delete origin-scoped WebStorage only for the provider
    // being replaced.
    private fun clearWebSession(source: String, result: MethodChannel.Result) {
        val cookies = WebSessionCookies(source)
        val storage = WebStorage.getInstance()
        for (origin in webStorageOrigins(source)) {
            storage.deleteOrigin(origin)
        }
        val engine = channel
        val manager = CookieManager.getInstance()
        val deletions = cookies.deletions(manager::getCookie)
        if (deletions.isEmpty()) return result.success(null)
        var remaining = deletions.size
        var failed = false
        for ((url, cookie) in deletions) {
            manager.setCookie(url, cookie) { success ->
                if (!success) failed = true
                if (--remaining == 0 && attached && engine === channel) {
                    if (failed || cookies.hasSession(manager::getCookie)) {
                        result.error("AUTH", "无法清除旧账号 Cookie", null)
                    } else {
                        result.success(null)
                    }
                }
            }
        }
    }

    private fun webStorageOrigins(source: String): List<String> = when (source) {
        "xhs" -> listOf("https://www.xiaohongshu.com/", "https://xiaohongshu.com/")
        "tieba" -> listOf("https://tieba.baidu.com/", "https://passport.baidu.com/", "https://baidu.com/")
        "zhihu" -> listOf("https://www.zhihu.com/", "https://zhihu.com/", "https://api.zhihu.com/")
        else -> emptyList()
    }

    private fun dispatch(call: MethodCall, result: MethodChannel.Result) {
        val engine = channel
        fun respond(reply: () -> Unit) {
            mainHandler.post { if (attached && engine === channel) reply() }
        }
        fun enqueue(pool: ExecutorService, task: () -> Any?) {
            pool.execute {
                try {
                    val value = task()
                    respond { result.success(value) }
                } catch (error: Exception) {
                    respond { result.error(errorCode(error), error.message ?: error.javaClass.simpleName, null) }
                }
            }
        }

        val cache = images.cache
        when (call.method) {
            "media.cacheStats" -> return enqueue(executor) { cache.stats() }
            "media.clearDiskCache" -> return enqueue(executor) { cache.clear(); null }
        }
        val arguments = arguments(call)
        val requestId = arguments["requestId"] as? String ?: error("Missing requestId")
        if (call.method == "media.fetchImage") {
            return images.fetchImage(requestId, arguments) { outcome ->
                respond {
                    outcome.fold(
                        onSuccess = result::success,
                        onFailure = {
                            val code = if (it is java.net.SocketException) "IMAGE_DOWNLOAD_FAILED" else errorCode(it)
                            result.error(code, it.message, null)
                        },
                    )
                }
            }
        }
        val deadline = (arguments["deadlineMillis"] as? Number)?.toLong() ?: error("Missing deadlineMillis")
        // Reserve before enqueueing. Even a cancel delivered before the worker
        // starts is observed by Go. Release unused reservations on bad arguments.
        when (call.method.substringBefore('.')) {
            "tieba" -> {
                val core = requireNotNull(tieba)
                core.prepareRequest(requestId, deadline)
                enqueue(executor) {
                    try {
                        core.invoke(call.method, requestId, arguments)
                    } finally {
                        core.discardRequest(requestId)
                    }
                }
            }
            "zhihu" -> {
                val core = requireNotNull(zhihu)
                core.prepareRequest(requestId, deadline)
                enqueue(executor) {
                    try {
                        core.invoke(call.method, requestId, arguments)
                    } finally {
                        core.discardRequest(requestId)
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun Tieba.invoke(method: String, requestId: String, arguments: Map<*, *>): Any? =
        when (method) {
            "tieba.browse" -> {
                browseWithRequest(
                    requestId,
                    arguments["channel"]?.toString() ?: "recommend",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "tieba.search" -> {
                searchWithRequest(
                    requestId,
                    arguments["query"]?.toString() ?: "",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "tieba.forum" -> {
                forumWithRequest(
                    requestId,
                    arguments["forum"]?.toString() ?: "",
                    arguments["cursor"]?.toString() ?: "",
                    (arguments["sortType"] as? Number)?.toLong() ?: 0L,
                )
            }
            "tieba.searchForum" -> {
                searchForumWithRequest(
                    requestId,
                    arguments["forum"]?.toString() ?: "",
                    arguments["query"]?.toString() ?: "",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "tieba.followingForums" -> {
                followingForumsWithRequest(
                    requestId,
                )
            }
            "tieba.followingForumDetails" -> {
                followingForumDetailsWithRequest(
                    requestId,
                )
            }
            "tieba.followingAuthors" -> {
                followingAuthorsWithRequest(
                    requestId,
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "tieba.follow" -> {
                followWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["value"] as? Boolean ?: throw IllegalArgumentException("value is required"),
                )
                null
            }
            "tieba.following" -> {
                followingWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                )
            }
            "tieba.followForum" -> {
                followForumWithRequest(
                    requestId,
                    arguments["forum"]?.toString() ?: "",
                    arguments["value"] as? Boolean ?: throw IllegalArgumentException("value is required"),
                )
                null
            }
            "tieba.forumFollowing" -> {
                forumFollowingWithRequest(
                    requestId,
                    arguments["forum"]?.toString() ?: "",
                )
            }
            "tieba.detail" -> {
                detailWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                )
            }
            "tieba.profile" -> {
                profileWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "tieba.detailPage" -> {
                detailPageWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["cursor"]?.toString() ?: "",
                    arguments["reverse"] as? Boolean ?: false,
                    arguments["onlyOriginalPoster"] as? Boolean ?: false,
                )
            }
            "tieba.floorReplies" -> {
                floorRepliesWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "tieba.loginStatus" -> loginStatusWithRequest(requestId)
            "tieba.login" -> {
                loginWithCredentialRequest(
                    requestId,
                    arguments["credential"]?.toString() ?: "",
                )
            }
            else -> throw IllegalArgumentException("Unknown method $method")
        }

    private fun Zhihu.invoke(method: String, requestId: String, arguments: Map<*, *>): Any? =
        when (method) {
            "zhihu.browse" -> {
                browseWithRequest(
                    requestId,
                    arguments["channel"]?.toString() ?: "recommend",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "zhihu.follow" -> {
                followWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["value"] as? Boolean ?: throw IllegalArgumentException("value is required"),
                )
                null
            }
            "zhihu.following" -> {
                followingWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                )
            }
            "zhihu.profile" -> {
                profileWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "zhihu.followingAuthors" -> {
                followingAuthorsWithRequest(
                    requestId,
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "zhihu.search" -> {
                searchWithRequest(
                    requestId,
                    arguments["query"]?.toString() ?: "",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "zhihu.detail" -> {
                detailWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                )
            }
            "zhihu.comments" -> {
                commentsWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "zhihu.answers" -> {
                answersWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["cursor"]?.toString() ?: "",
                )
            }
            "zhihu.like" -> {
                likeWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["value"] as? Boolean ?: throw IllegalArgumentException("value is required"),
                )
                null
            }
            "zhihu.comment" -> {
                commentWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["body"]?.toString() ?: "",
                )
                null
            }
            "zhihu.reply" -> {
                replyWithRequest(
                    requestId,
                    arguments["ref"]?.toString() ?: "{}",
                    arguments["comment"]?.toString() ?: "{}",
                    arguments["body"]?.toString() ?: "",
                )
                null
            }
            "zhihu.login" -> {
                loginWithCredentialRequest(
                    requestId,
                    arguments["credential"]?.toString() ?: "",
                )
            }
            "zhihu.loginStatus" -> {
                loginStatusWithRequest(
                    requestId,
                )
            }
            else -> throw IllegalArgumentException("Unknown method $method")
        }

    private fun arguments(call: MethodCall): Map<*, *> =
        call.arguments as? Map<*, *> ?: throw IllegalArgumentException("${call.method} requires arguments")

    private fun readZhihuWebCookieHeader(result: MethodChannel.Result) {
        try {
            val manager = CookieManager.getInstance()
            result.success(
                zhihuCookies(manager.getCookie("https://www.zhihu.com/").orEmpty()).joinToString("; "),
            )
        } catch (_: Throwable) {
            result.error("COOKIE_FAILED", "知乎网页登录凭据读取或恢复失败", null)
        }
    }

    private fun restoreZhihuWebCookies(credential: String, result: MethodChannel.Result) {
        try {
            val manager = CookieManager.getInstance()
            val cookies = zhihuCookies(credential)
            require(cookies.size == 3) { "知乎网页登录凭据不完整" }
            val engine = channel
            var remaining = cookies.size
            var accepted = true
            for (cookie in cookies) {
                val httpOnly = if (cookie.startsWith("z_c0=")) "; HttpOnly" else ""
                manager.setCookie("https://www.zhihu.com/", "$cookie; Domain=.zhihu.com; Path=/; Secure$httpOnly") { success ->
                    accepted = accepted && success
                    remaining--
                    if (remaining == 0) {
                        manager.flush()
                        if (attached && engine === channel) {
                            if (accepted) result.success(null)
                            else result.error("COOKIE_FAILED", "知乎网页登录凭据恢复失败", null)
                        }
                    }
                }
            }
        } catch (_: Throwable) {
            result.error("COOKIE_FAILED", "知乎网页登录凭据读取或恢复失败", null)
        }
    }

    private fun zhihuCookies(header: String): List<String> {
        require(!header.contains('\r') && !header.contains('\n'))
        val allowed = setOf("_xsrf", "d_c0", "z_c0")
        return header.split(';').map { it.trim() }
            .filter { it.substringBefore('=') in allowed && it.substringAfter('=', "").isNotEmpty() }
            .distinctBy { it.substringBefore('=') }
    }

    private fun errorCode(error: Throwable): String {
        val message = error.message.orEmpty().lowercase()
        return when {
            "context canceled" in message || "cancelled" in message -> "CANCELLED"
            "deadline exceeded" in message || "timeout" in message || "超时" in message -> "TIMEOUT"
            error is IllegalArgumentException || "invalid" in message || "不能为空" in message -> "INVALID_ARGUMENT"
            "登录" in message || "bduss" in message || "cookie" in message || "credential" in message -> "AUTH"
            else -> "CORE"
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        channel.setMethodCallHandler(null)
        executor.shutdownNow()
        images.close()
        tieba?.close()
        tieba = null
        zhihu?.close()
        zhihu = null
    }
}
