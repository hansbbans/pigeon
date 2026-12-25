package com.hans.pigeon.reader

import java.util.Locale
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.select.NodeTraversor
import org.jsoup.select.NodeVisitor

internal fun safeLink(raw: String?): String? {
    val url = raw?.toHttpUrlOrNull() ?: return null
    return url.takeIf { it.username.isEmpty() && it.password.isEmpty() }?.toString()
}

internal fun Story.originalLink() = safeLink(originalURL)?.takeIf { it.length <= 2048 }

internal fun Story.emailLink(): String? {
    val row = readerId.substringAfterLast('/').toLongOrNull(16)?.takeIf { it > 0 } ?: return null
    return "$PIGEON?article=$row"
}

/** Match the web reader's email-only fallback. A bare URL can be extracted
 * by other Pigeon clients. Never replace an existing extraction with a teaser. */
internal fun Story.saveLink(): SaveLink? {
    val label = title.ifBlank { "Untitled" }.take(240)
    originalLink()?.let { return SaveLink(it, label) }
    val address = emailLink() ?: return null
    val body = html?.takeIf { it.isNotBlank() } ?: text?.takeIf { it.isNotBlank() }?.let {
        "<p>" + org.jsoup.nodes.Entities.escape(it).replace("\n", "<br>") + "</p>"
    } ?: return null
    if (body.toByteArray().size > 900_000) return null
    val link = SaveLink(address, label, SaveBody(body))
    return link.takeIf { json.encodeToString(SaveLink.serializer(), it).toByteArray().size < 2_000_000 }
}

internal enum class Style { HEADING, BOLD, ITALIC, CODE, LINK }
internal data class Run(val first: Int, val end: Int, val style: Style, val url: String? = null)
internal data class ArticleText(val text: String, val styles: List<Run> = emptyList())

/** Parse locally. No browser, external stylesheet, image request or executable markup. */
internal fun Story.articleText(): ArticleText {
    val fallback = text?.trim().orEmpty()
    if (html.isNullOrBlank()) return ArticleText(fallback)
    val root = Jsoup.parseBodyFragment(html, safeLink(originalURL).orEmpty()).body()
    root.select("script,style,iframe,object,embed,form,svg,canvas,noscript,template,video,audio,[hidden],[aria-hidden=true]").remove()
    root.select("[style]").filter { node ->
        val css = node.attr("style").lowercase(Locale.ROOT).replace(" ", "")
        "display:none" in css || "visibility:hidden" in css
    }.forEach { it.remove() }
    val output = StringBuilder()
    val styles = mutableListOf<Run>()
    val starts = mutableMapOf<Element, Int>()
    var preformatted = 0
    var space = false

    fun lineBreak(count: Int = 1) {
        space = false
        if (output.isEmpty()) return
        if (output.last() != '\n') output.append('\n')
        if (count == 2 && output.getOrNull(output.lastIndex - 1) != '\n') output.append('\n')
    }

    fun words(input: String) {
        for (c in input) {
            if (preformatted == 0 && c.isWhitespace()) {
                space = true
            } else {
                if (space && output.isNotEmpty() && output.last() != '\n') output.append(' ')
                space = false
                output.append(c)
            }
        }
    }

    NodeTraversor.traverse(object : NodeVisitor {
        override fun head(node: Node, depth: Int) {
            if (node is TextNode) words(node.wholeText)
            if (node !is Element) return
            when (node.normalName()) {
                "br", "hr", "tr" -> lineBreak()
                "p", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6" -> lineBreak(2)
                "li" -> { lineBreak(); words("• ") }
                "pre" -> { lineBreak(2); preformatted++ }
                "img" -> node.attr("alt").trim().takeIf { it.length > 2 }?.let { words(" [$it] ") }
                else -> if (node.isBlock) lineBreak()
            }
            starts[node] = output.length
        }

        override fun tail(node: Node, depth: Int) {
            if (node !is Element) return
            val start = starts.remove(node) ?: return
            val tag = node.normalName()
            if (output.length > start) {
                fun span(style: Style, url: String? = null) { styles.add(Run(start, output.length, style, url)) }
                when (tag) {
                    "h1", "h2", "h3", "h4", "h5", "h6" -> span(Style.HEADING)
                    "b", "strong" -> span(Style.BOLD)
                    "em", "i", "blockquote" -> span(Style.ITALIC)
                    "code", "pre" -> span(Style.CODE)
                    "a" -> safeLink(node.absUrl("href"))?.let { span(Style.LINK, it) }
                }
            }
            when (tag) {
                "pre" -> { preformatted--; lineBreak(2) }
                "p", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6" -> lineBreak(2)
                "td", "th" -> space = true
                else -> if (node.isBlock) lineBreak()
            }
        }
    }, root)
    val result = output.toString().trimEnd()
    if (result.isBlank()) return ArticleText(fallback)
    return ArticleText(result, styles.filter { it.first < result.length }.map { it.copy(end = minOf(it.end, result.length)) })
}
