package com.hans.pigeon.reader

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt
import kotlinx.serialization.json.JsonPrimitive

@Composable
internal fun StoryPage(model: ReaderViewModel, keys: PageKeys, onLink: (String) -> Unit) {
    val open = model.current ?: return
    val story = open.story
    val original = safeLink(story.originalURL)
    val ink = LocalInk.current
    val entries = model.library.entries
    val saveLabel = remember(story.id, entries) {
        val url = story.originalLink() ?: story.emailLink()
        when {
            entries.any { it.story.id == story.id && it.saving } -> "Queued"
            url != null && entries.any { it.story.saved && !it.story.isRead && it.story.originalURL == url } -> "Saved"
            else -> "Save"
        }
    }
    Column(Modifier.fillMaxSize().padding(horizontal = 12.dp)) {
        Header(story.displaySource(), model::back) {
            Action("Aa", description = "Reading settings") { model.show(Panel.SETTINGS) }
        }
        model.notice?.let { Message(it) { model.notice = null } }
        if (open.problem != null || open.article == null) {
            Column(
                Modifier.fillMaxWidth().weight(1f).padding(16.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(story.title, color = ink.body, fontFamily = readingFace(model.library.settings.font),
                    fontSize = 26.sp, lineHeight = 31.sp, textAlign = TextAlign.Center)
                Spacer(Modifier.height(16.dp))
                Text(open.problem ?: "Opening story…", color = ink.secondary, textAlign = TextAlign.Center)
                if (open.problem != null) Action("Try again") { model.open(story) }
            }
        } else {
            key(story.id) {
                ReadingSurface(open, model.library.settings, model.eInk, keys, onLink, model::firstLayout, model::moved,
                    Modifier.weight(1f).fillMaxWidth())
            }
        }
        Rule(heavy = true)
        Row(Modifier.fillMaxWidth()) {
            val action = if (story.saved) {
                if (story.isRead) "Unarchive" else "Archive"
            } else if (story.isRead) "Mark unread" else "Mark read"
            Action(action, Modifier.weight(1.3f), enabled = open.article != null || open.problem != null) {
                model.setRead(!story.isRead)
            }
            Action(if (story.isStarred) "★ Starred" else "☆ Star", Modifier.weight(1f),
                selected = story.isStarred, enabled = open.article != null || open.problem != null) { model.toggleStar() }
            if (story.saved) {
                Action("Remove", Modifier.weight(1f)) { model.show(Panel.REMOVE) }
            } else {
                Action(saveLabel, Modifier.weight(1f), enabled = saveLabel == "Save",
                    selected = saveLabel == "Saved") { model.save() }
            }
            if (original != null) Action("Original", Modifier.weight(1f)) { onLink(original) }
        }
    }
}

@Composable
internal fun Confirmation(title: String, detail: String, confirm: String, accept: () -> Unit, back: () -> Unit) {
    val ink = LocalInk.current
    Box(Modifier.fillMaxSize().padding(28.dp), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 440.dp)) {
            Rule(heavy = true)
            Spacer(Modifier.height(16.dp))
            Text(title, fontSize = 30.sp, fontFamily = readingFace(), color = ink.body)
            Spacer(Modifier.height(12.dp))
            Text(detail, fontSize = 17.sp, lineHeight = 23.sp, color = ink.body)
            Spacer(Modifier.height(30.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Action("Cancel", Modifier.weight(1f), outlined = true, onClick = back)
                Action(confirm, Modifier.weight(1f), selected = true, onClick = accept)
            }
        }
    }
}

@Composable
internal fun SettingsPage(model: ReaderViewModel) {
    val settings = model.library.settings
    val ink = LocalInk.current
    val choices = listOf(
        Choice("Theme", "theme", ReadingSettings::theme, ReadingSettings.themes,
            listOf("System", "Light", "Sepia", "Dark gray", "Black")),
        Choice("Typeface", "font", ReadingSettings::font, ReadingSettings.fonts,
            listOf("Geist Serif", "Allo", "Serif", "Sans serif", "System")),
        Choice("Mark read", "markRead", ReadingSettings::markRead, ReadingSettings.policies,
            listOf("On open", "After 60%", "Manual")),
    )
    Column(Modifier.fillMaxSize().padding(horizontal = 20.dp)) {
        Header("Reading settings", model::back)
        Spacer(Modifier.height(12.dp))
        Kicker("On this device")
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("E-ink mode", Modifier.weight(1f), fontWeight = FontWeight.SemiBold, color = ink.body)
            Action("Pages", selected = model.eInk) { model.useEInk(true) }
            Action("Scroll", selected = !model.eInk) { model.useEInk(false) }
        }
        Text(
            if (model.eInk) "Black on white. Turn pages with the volume keys or tap the page edges."
            else "Scroll continuously. The theme below sets the page color.",
            fontSize = 14.sp, lineHeight = 19.sp, color = ink.secondary,
        )
        Spacer(Modifier.height(14.dp))
        Rule(heavy = true)
        Spacer(Modifier.height(12.dp))
        Kicker("Shared reading preferences")
        if (model.status == SyncStatus.LOCAL_SETTINGS) {
            Message("Saved on this device until the server update.")
        }
        val rowHeight = 62.dp * LocalDensity.current.fontScale.coerceAtLeast(1f)
        StaticRows(if (model.status == SyncStatus.LOGIN) 10 else 9, rowHeight, Unit) { index ->
            when (index) {
                0, 1, 6 -> {
                    val choice = choices[if (index == 6) 2 else index]
                    Stepper(choice.label, choice.labels[choice.index(settings)], cycle = true) { delta ->
                        model.setting(choice.key) { current ->
                            val i = (choice.index(current) + delta).mod(choice.options.size)
                            JsonPrimitive(choice.options[i])
                        }
                    }
                }
                2 -> NumberSetting(model, "Text size", "fontSize", ReadingSettings::fontSize, 14f, 28f, 1f)
                3 -> NumberSetting(model, "Line spacing", "lineHeight", ReadingSettings::lineHeight, 1.2f, 2.2f, .05f)
                4 -> NumberSetting(model, "Margins", "margins", ReadingSettings::margins, 0f, 64f, 4f)
                5 -> NumberSetting(model, "Column width", "width", ReadingSettings::width, 480f, 960f, 40f)
                7 -> Row(Modifier.fillMaxWidth().height(60.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Reading time", Modifier.weight(1f), color = ink.body)
                    Action(if (settings.showReadingTime) "Shown" else "Hidden", selected = settings.showReadingTime) {
                        model.setting("showReadingTime") { JsonPrimitive(!it.showReadingTime) }
                    }
                }
                8 -> Action("Sign out", Modifier.fillMaxWidth()) { model.show(Panel.SIGN_OUT) }
                9 -> Action("Sign in again", Modifier.fillMaxWidth(), selected = true, onClick = model::reconnect)
            }
            Rule()
        }
    }
}

private data class Choice(
    val label: String, val key: String, val value: (ReadingSettings) -> String,
    val options: List<String>, val labels: List<String>,
) {
    fun index(settings: ReadingSettings) = options.indexOf(value(settings))
}

@Composable
private fun NumberSetting(
    model: ReaderViewModel, label: String, key: String, field: (ReadingSettings) -> Float, min: Float, max: Float, step: Float,
) {
    val value = field(model.library.settings)
    val display = value.toString().removeSuffix(".0")
    Stepper(label, display, lower = value > min, higher = value < max) { delta ->
        model.setting(key) {
            val next = ((field(it) + step * delta) * 100).roundToInt() / 100f
            JsonPrimitive(next.coerceIn(min, max))
        }
    }
}

@Composable
private fun Stepper(
    label: String, value: String, cycle: Boolean = false, lower: Boolean = true, higher: Boolean = true,
    change: (Int) -> Unit,
) {
    val ink = LocalInk.current
    Row(Modifier.fillMaxWidth().height(60.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), fontSize = 16.sp, lineHeight = 18.sp, color = ink.body)
        Action(if (cycle) "‹" else "−", enabled = lower, description = "Decrease $label") { change(-1) }
        Text(value, Modifier.weight(1f), fontSize = 16.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center, color = ink.body)
        Action(if (cycle) "›" else "+", enabled = higher, description = "Increase $label") { change(1) }
    }
}
