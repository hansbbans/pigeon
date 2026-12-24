package com.hans.pigeon.reader

import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.floatOrNull

internal data class ReadingSettings(
    val theme: String = "system",
    val font: String = "geist",
    val fontSize: Float = 18f,
    val lineHeight: Float = 1.55f,
    val margins: Float = 20f,
    val width: Float = 640f,
    val markRead: String = "opened",
    val showReadingTime: Boolean = true,
) {
    companion object {
        val themes = listOf("system", "light", "sepia", "dark-gray", "dark")
        val fonts = listOf("geist", "allo", "serif", "sans", "system")
        val policies = listOf("opened", "progress", "manual")

        fun from(
            values: Map<String, JsonPrimitive>,
            localFont: String? = null,
            localTheme: String? = null,
        ): ReadingSettings {
            fun choice(key: String, allowed: List<String>, fallback: String? = null) =
                values[key]?.content?.takeIf { it in allowed } ?: fallback?.takeIf { it in allowed } ?: allowed.first()
            fun number(key: String, low: Float, high: Float, default: Float) =
                values[key]?.floatOrNull?.takeIf { it.isFinite() }?.coerceIn(low, high) ?: default

            return ReadingSettings(
                theme = choice("theme", themes, localTheme),
                font = choice("font", fonts, localFont),
                fontSize = number("fontSize", 14f, 28f, 18f),
                lineHeight = number("lineHeight", 1.2f, 2.2f, 1.55f),
                margins = number("margins", 0f, 64f, 20f),
                width = number("width", 480f, 960f, 640f),
                markRead = choice("markRead", policies),
                showReadingTime = values["showReadingTime"]?.booleanOrNull ?: true,
            )
        }
    }

    fun markOnOpen(story: Story) = !story.saved && !story.isRead && markRead == "opened"

    /** Only call for a user move in a document with more than one page. */
    fun markAfterMove(story: Story, fraction: Float): Boolean {
        if (story.isRead || markRead == "manual") return false
        return if (story.saved) {
            story.mediaKind != "video" && story.extractionState == "done" && fraction >= .97f
        } else markRead == "progress" && fraction >= .6f
    }
}
