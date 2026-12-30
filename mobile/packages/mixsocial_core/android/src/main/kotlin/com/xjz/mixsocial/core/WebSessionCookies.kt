package com.xjz.mixsocial.core

internal class WebSessionCookies(source: String) {
    private val hosts = when (source) {
        "tieba" -> listOf("baidu.com", "tieba.baidu.com", "passport.baidu.com")
        "zhihu" -> listOf("zhihu.com", "www.zhihu.com", "api.zhihu.com")
        "xhs" -> listOf("xiaohongshu.com", "www.xiaohongshu.com")
        else -> throw IllegalArgumentException("Unknown cookie origin")
    }

    // CookieManager exposes neither Domain nor host-only flags. Expire every
    // valid scope for each visible name, including explicit subdomain cookies.
    fun deletions(read: (String) -> String?): Set<Pair<String, String>> = buildSet {
        for (host in hosts) {
            val url = "https://$host/"
            for (name in names(read(url))) {
                val expired = "$name=; Path=/; Max-Age=0; Secure"
                add(url to expired)
                if (name.startsWith("__Host-")) continue
                for (domain in hosts) {
                    if (host == domain || host.endsWith(".$domain")) {
                        add(url to "$expired; Domain=$domain")
                    }
                }
            }
        }
    }

    fun hasSession(read: (String) -> String?): Boolean = hosts.any { host ->
        names(read("https://$host/")).any { it in sessionNames }
    }

    private fun names(header: String?) = header.orEmpty().split(';')
        .map { it.substringBefore('=').trim() }.filter { it.isNotEmpty() }

    private companion object {
        val sessionNames = setOf("web_session", "BDUSS", "BDUSS_BFESS", "STOKEN", "z_c0", "_xsrf", "d_c0")
    }
}
