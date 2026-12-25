package com.hans.pigeon.reader

import android.graphics.Typeface
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

@Immutable
internal data class Ink(val paper: Color, val body: Color, val secondary: Color, val rule: Color, val link: Color) {
    companion object {
        fun forReader(eInk: Boolean, theme: String, dark: Boolean) = when {
            eInk -> Ink(Color.White, Color.Black, Color.Black, Color.Black, Color.Black)
            theme == "sepia" -> Ink(Color(0xFFF6ECD1), Color(0xFF2F281E), Color(0xFF6B5D45), Color(0xFFB9A57C), Color(0xFF735C17))
            theme == "dark-gray" -> Ink(Color(0xFF1C1C1E), Color.White, Color(0xFFAEAEB2), Color(0xFF636366), Color(0xFF64D2FF))
            theme == "dark" || (theme == "system" && dark) ->
                Ink(Color.Black, Color(0xFFFAFAFA), Color(0xFFB7C1C8), Color(0xFF63717A), Color(0xFF75C7FF))
            else -> Ink(Color.White, Color(0xFF151515), Color(0xFF505860), Color(0xFFAEB7BD), Color(0xFF075F9A))
        }
    }
}

internal val LocalInk = staticCompositionLocalOf { Ink.forReader(true, "light", false) }
internal val PageControlsHeight = 52.dp

@Composable
internal fun readingFace(name: String = "geist"): FontFamily {
    val assets = LocalContext.current.assets
    return remember(name) {
        when (name) {
            "geist" -> FontFamily(Typeface.createFromAsset(assets, "GeistSerif-Regular.ttf"))
            "allo" -> FontFamily(Typeface.createFromAsset(assets, "Allo-Regular.otf"))
            "serif" -> FontFamily.Serif
            else -> FontFamily.SansSerif
        }
    }
}

internal fun Story.dateLabel(): String = try {
    Instant.parse(receivedAt).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("MMM d", Locale.getDefault()))
} catch (_: java.time.DateTimeException) {
    receivedAt.take(10)
}

internal fun Story.readingTime(settings: ReadingSettings): String? {
    if (!settings.showReadingTime) return null
    if (mediaKind == "video") return durationSeconds?.let { "${(it + 59) / 60} min video" } ?: "Video"
    return wordCount?.takeIf { it > 0 }?.let { "${(it + 219) / 220} min read" }
}

@Composable
internal fun Modifier.press(enabled: Boolean = true, onClick: () -> Unit): Modifier =
    clickable(
        interactionSource = remember { MutableInteractionSource() },
        indication = null,
        role = Role.Button,
        enabled = enabled,
        onClick = onClick,
    )

@Composable
internal fun Rule(heavy: Boolean = false) {
    Box(Modifier.fillMaxWidth().height(if (heavy) 2.dp else 1.dp).background(LocalInk.current.rule))
}

@Composable
internal fun Action(
    label: String,
    modifier: Modifier = Modifier,
    selected: Boolean = false,
    enabled: Boolean = true,
    outlined: Boolean = false,
    description: String? = null,
    onClick: () -> Unit,
) {
    val ink = LocalInk.current
    Box(
        modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .then(if (outlined) Modifier.border(1.dp, ink.body) else Modifier)
            .background(if (selected) ink.body else ink.paper)
            .then(if (description != null) Modifier.semantics { contentDescription = description } else Modifier)
            .press(enabled, onClick).padding(horizontal = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label, color = when { selected -> ink.paper; !enabled -> ink.body.copy(alpha = .5f); else -> ink.body },
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
            fontSize = 15.sp, lineHeight = 17.sp, maxLines = 2, textAlign = TextAlign.Center, overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
internal fun Kicker(text: String, modifier: Modifier = Modifier) {
    Text(
        text.uppercase(Locale.getDefault()), modifier, color = LocalInk.current.secondary,
        fontSize = 12.sp, fontWeight = FontWeight.Bold, letterSpacing = .9.sp,
        maxLines = 1, overflow = TextOverflow.Ellipsis,
    )
}

@Composable
internal fun PageControls(index: Int, count: Int, turn: (Int) -> Unit) {
    val ink = LocalInk.current
    Column(Modifier.height(PageControlsHeight)) {
        Rule()
        Row(Modifier.fillMaxWidth().weight(1f), verticalAlignment = Alignment.CenterVertically) {
            Action("‹  Previous", Modifier.weight(1f), enabled = index > 0) { turn(-1) }
            Text("${index + 1} / $count", color = ink.body, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Action("Next  ›", Modifier.weight(1f), enabled = index + 1 < count) { turn(1) }
        }
    }
}

@Composable
internal fun Header(title: String, back: () -> Unit, trailing: @Composable () -> Unit = {}) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
        Action("‹  Back", onClick = back)
        Text(title, Modifier.weight(1f).padding(horizontal = 12.dp), color = LocalInk.current.body,
            textAlign = TextAlign.Center, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Box(Modifier.defaultMinSize(minWidth = 64.dp), contentAlignment = Alignment.CenterEnd) { trailing() }
    }
    Rule(heavy = true)
}
