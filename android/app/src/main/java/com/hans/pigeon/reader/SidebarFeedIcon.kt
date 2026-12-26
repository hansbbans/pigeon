package com.hans.pigeon.reader

import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.unit.dp
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

private val faviconService = "https://www.google.com/s2/favicons".toHttpUrl()
private val domainName = Regex("""(?:[a-zA-Z0-9-]{1,63}\.)+[a-zA-Z][a-zA-Z0-9-]{1,62}""")
private val iconHosts = setOf("t0.gstatic.com", "t1.gstatic.com", "t2.gstatic.com", "t3.gstatic.com")

private fun HttpUrl.safeOrigin() = isHttps && port == 443 && username.isEmpty() && password.isEmpty()

// Match src/favicon.ts. Never load arbitrary feed-supplied URLs, credentials,
// tracking parameters or a redirect to the publisher's site.
internal fun sidebarIconURL(raw: String?): HttpUrl? {
    val url = raw?.toHttpUrlOrNull() ?: return null
    if (!url.safeOrigin() || url.host != faviconService.host || url.encodedPath != faviconService.encodedPath) return null
    val domain = url.queryParameter("domain") ?: return null
    if (domain.length > 253 || !domainName.matches(domain)) return null
    return faviconService.newBuilder().addQueryParameter("domain", domain).addQueryParameter("sz", "32").build()
}

internal fun sidebarIconRedirect(location: String?): HttpUrl? = location?.toHttpUrlOrNull()?.takeIf {
    it.safeOrigin() && it.host in iconHosts && it.encodedPath == "/faviconV2"
}

private object SidebarIcons {
    private const val MAX_BYTES = 64 * 1024L
    private val io = Dispatchers.IO.limitedParallelism(3)
    private val cache = LruCache<HttpUrl, ImageBitmap>(128)
    private val client by lazy {
        OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .callTimeout(5, TimeUnit.SECONDS).build()
    }

    fun cached(url: HttpUrl): ImageBitmap? = cache.get(url)

    suspend fun load(url: HttpUrl): ImageBitmap? = withContext(io) {
        cached(url) ?: try {
            fetch(url, allowRedirect = true)?.let { bytes ->
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                if (bounds.outWidth !in 1..128 || bounds.outHeight !in 1..128) return@let null
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()?.also { cache.put(url, it) }
            }
        } catch (_: IOException) {
            null
        }
    }

    private fun fetch(url: HttpUrl, allowRedirect: Boolean): ByteArray? {
        val request = Request.Builder().url(url).build()
        val next = client.newCall(request).execute().use { response ->
            if (response.isRedirect && allowRedirect) return@use sidebarIconRedirect(response.header("Location"))
            if (!response.isSuccessful) return null
            val body = response.body ?: return null
            if (body.contentType()?.type != "image" || body.contentLength() > MAX_BYTES) return null
            // Bound chunked and transparently decompressed responses too.
            val source = body.source()
            if (source.request(MAX_BYTES + 1)) return null
            return source.readByteArray()
        }
        return next?.let { fetch(it, allowRedirect = false) }
    }
}

@Composable
internal fun SidebarFeedIcon(feed: Feed, tint: Color) {
    val url = remember(feed.iconURL) { sidebarIconURL(feed.iconURL) }
    val bitmap = if (url == null) null else key(url) {
        val icon by produceState(SidebarIcons.cached(url)) { if (value == null) value = SidebarIcons.load(url) }
        icon
    }
    if (bitmap == null) {
        SidebarIcon(SidebarGlyph.NEWSPAPER, tint)
    } else {
        Image(bitmap, contentDescription = null,
            modifier = Modifier.size(22.dp).clip(RoundedCornerShape(4.dp)).background(Color.White))
    }
}
