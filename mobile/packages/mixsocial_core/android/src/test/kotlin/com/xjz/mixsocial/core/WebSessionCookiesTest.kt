package com.xjz.mixsocial.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WebSessionCookiesTest {
    @Test fun expiresHostOnlyExplicitSubdomainAndParentCookies() {
        for ((source, host, name) in listOf(
            Triple("xhs", "www.xiaohongshu.com", "web_session"),
            Triple("tieba", "tieba.baidu.com", "BDUSS"),
            Triple("tieba", "passport.baidu.com", "STOKEN"),
            Triple("zhihu", "www.zhihu.com", "z_c0"),
            Triple("zhihu", "api.zhihu.com", "z_c0")
        )) {
            val cookies = WebSessionCookies(source)
            val url = "https://$host/"
            val expired = "$name=; Path=/; Max-Age=0; Secure"
            val header = { origin: String -> if (origin == url) "__Host-id=1; $name=x; $name=y" else null }
            assertEquals(setOf(
                url to expired,
                url to "$expired; Domain=$host",
                url to "$expired; Domain=${host.substringAfter('.')}",
                url to "__Host-id=; Path=/; Max-Age=0; Secure"
            ), cookies.deletions(header))
            assertTrue(cookies.hasSession(header))
            assertFalse(cookies.hasSession { "guest=1" })
        }
    }
}
