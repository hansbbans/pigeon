package com.hans.pigeon.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlin.math.max
import kotlin.math.roundToInt

@Composable
internal fun Input(
    value: String, hint: String, password: Boolean = false,
    change: (String) -> Unit, submit: () -> Unit,
) {
    val ink = LocalInk.current
    BasicTextField(
        value, change,
        modifier = Modifier.fillMaxWidth().border(1.dp, ink.rule).padding(16.dp).testTag(hint),
        textStyle = TextStyle(fontSize = 17.sp, color = ink.body), cursorBrush = SolidColor(ink.body),
        singleLine = true,
        visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions(
            keyboardType = if (password) KeyboardType.Password else KeyboardType.Text,
            imeAction = if (password) ImeAction.Go else ImeAction.Search,
        ),
        keyboardActions = KeyboardActions(onGo = { submit() }, onSearch = { submit() }),
        decorationBox = { inner ->
            Box {
                if (value.isEmpty()) Text(hint, color = ink.secondary, fontSize = 17.sp)
                inner()
            }
        },
    )
}

@Composable
internal fun SignIn(model: ReaderViewModel) {
    val ink = LocalInk.current
    var password by remember { mutableStateOf("") }
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    fun submit() {
        focus.clearFocus()
        keyboard?.hide()
        model.signIn(password)
        password = ""
    }
    BoxWithConstraints(Modifier.fillMaxSize().padding(horizontal = 24.dp), contentAlignment = Alignment.Center) {
        val compact = maxHeight < 380.dp
        Column(Modifier.widthIn(max = 400.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            if (!compact) {
                Rule(heavy = true)
                Text("Pigeon", fontFamily = readingFace(), color = ink.body, fontSize = 56.sp,
                    modifier = Modifier.padding(vertical = 12.dp))
                Rule()
                Spacer(Modifier.height(32.dp))
            }
            Text("Sign in to pigeon.hanscho.com", fontSize = 17.sp, fontWeight = FontWeight.SemiBold, color = ink.body)
            Spacer(Modifier.height(16.dp))
            Input(password, "Password", password = true, change = { password = it }, submit = ::submit)
            Spacer(Modifier.height(12.dp))
            Action(if (model.signingIn) "Signing in…" else "Sign in", Modifier.fillMaxWidth(),
                selected = true, enabled = !model.signingIn && password.isNotEmpty(), onClick = ::submit)
            model.notice?.let { Message(it) }
            if (!compact) {
                Spacer(Modifier.height(24.dp))
                Text("Pigeon keeps recent stories on this device for offline reading.",
                    color = ink.secondary, fontSize = 15.sp, lineHeight = 21.sp, textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
internal fun Message(message: String, dismiss: (() -> Unit)? = null) {
    val ink = LocalInk.current
    Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(message, Modifier.weight(1f), color = ink.body, fontSize = 14.sp, lineHeight = 19.sp)
        if (dismiss != null) Action("Dismiss", onClick = dismiss)
    }
}

@Composable
internal fun LibraryPage(model: ReaderViewModel) {
    val library = model.library
    val ink = LocalInk.current
    val shelf = model.shelf
    val filter = model.feed
    val query = model.search.trim()
    val stories = remember(library.entries, shelf, filter, query) {
        library.entries.filter { entry ->
            val story = entry.story
            shelf.matches(entry) && (filter == null || story.feedKey == filter) &&
                (query.isEmpty() || story.title.contains(query, true) || story.source.contains(query, true)
                    || story.author?.contains(query, true) == true)
        }
    }
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Action("Feeds", Modifier.weight(1f)) { model.show(Panel.FEEDS) }
            Text("Pigeon", Modifier.weight(2f), color = ink.body, fontFamily = readingFace(),
                fontSize = 36.sp, textAlign = TextAlign.Center, maxLines = 1)
            Action("Settings", Modifier.weight(1f)) { model.show(Panel.SETTINGS) }
        }
        Rule(heavy = true)
        Row(Modifier.fillMaxWidth()) {
            Shelf.entries.forEach { section ->
                Action(section.label, Modifier.weight(if (section == Shelf.ALL) .7f else 1f),
                    selected = section == shelf) { model.select(section) }
            }
        }
        Rule()
        if (query.isNotEmpty() || filter != null) {
            val name = library.feeds.firstOrNull { it.feedKey == filter }?.title
            Row(verticalAlignment = Alignment.CenterVertically) {
                Kicker(listOfNotNull(name, query.ifBlank { null }).joinToString("  ·  "), Modifier.weight(1f))
                Action("Clear") { model.select(shelf) }
            }
        }
        LibraryStatus(model, stories)
        Rule()
        val resume = library.resume
        if (shelf == Shelf.UNREAD && query.isEmpty() && filter == null && resume != null &&
            resume.entry.story.id != stories.firstOrNull()?.story?.id) {
            val story = resume.entry.story
            Row(Modifier.fillMaxWidth().press { model.open(story) }.padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).padding(end = 16.dp)) {
                    Kicker("${(resume.fraction * 100).roundToInt()}% read  ·  ${story.source}")
                    Text(story.title, fontFamily = readingFace(library.settings.font), color = ink.body,
                        fontSize = 18.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Text("Continue", fontWeight = FontWeight.Bold, color = ink.body, fontSize = 15.sp)
            }
            Rule(heavy = true)
        }
        if (stories.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    val message = when {
                        library.entries.isEmpty() && model.progress != null -> "Opening your library…"
                        query.isNotEmpty() -> "No matching stories"
                        filter != null -> "No stories in this feed"
                        shelf == Shelf.UNREAD -> "You’re caught up"
                        shelf == Shelf.SAVED -> "No saved stories"
                        shelf == Shelf.ARCHIVE -> "No archived saves"
                        shelf == Shelf.STARRED -> "No starred stories"
                        else -> "No stories yet"
                    }
                    Text(message, fontFamily = readingFace(), color = ink.body, fontSize = 26.sp)
                    if (shelf != Shelf.ALL || filter != null || query.isNotEmpty()) {
                        Action("See all stories") { model.select(Shelf.ALL) }
                    }
                }
            }
        } else if (model.eInk) {
            PagedStories(model, stories)
        } else {
            LazyColumn(Modifier.fillMaxSize()) {
                items(stories, key = { it.story.id }) { entry ->
                    StoryCell(model, entry, lead = false, modifier = Modifier.fillMaxWidth())
                    Rule()
                }
            }
        }
    }
}

@Composable
private fun LibraryStatus(model: ReaderViewModel, entries: List<Entry>) {
    val ink = LocalInk.current
    val library = model.library
    val offline = entries.count { it.offline }
    val pending = library.queued
    val sync = remember(library.lastSync) {
        library.lastSync?.let { Instant.ofEpochMilli(it).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm")) }
    }
    val status = when (model.status) {
        SyncStatus.CURRENT -> null
        SyncStatus.OFFLINE -> "Offline. Downloaded stories are available."
        SyncStatus.LOCAL_SETTINGS -> "Reading settings and positions stay here until the server update."
        SyncStatus.LOGIN -> "Your session expired. Sign in again in Settings."
        SyncStatus.RETRY -> "Could not finish syncing. Your changes are on this device."
    }
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        val summary = when {
            pending > 0 -> "$pending pending  ·  $offline offline"
            sync != null -> "${entries.size} stories  ·  $offline offline  ·  $sync"
            else -> "${entries.size} stories  ·  $offline offline"
        }
        Text(model.downloadProgress ?: model.progress ?: summary,
            Modifier.weight(1f), fontSize = 13.sp, lineHeight = 15.sp, color = ink.secondary,
            maxLines = 2, overflow = TextOverflow.Ellipsis)
        Action(if (model.downloadProgress == null) "Download" else "Stop",
            enabled = model.downloadProgress != null || entries.any { it.needsDownload }) {
            model.download(entries)
        }
        Action("Sync", enabled = model.progress == null) { model.refresh() }
    }
    if (status != null) Message(status)
    model.notice?.let { Message(it) { model.notice = null } }
}

@Composable
private fun PagedStories(model: ReaderViewModel, entries: List<Entry>) {
    val density = LocalDensity.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val twin = maxWidth >= (540 * density.fontScale).dp
        val height = (maxHeight - PageControlsHeight).value / density.fontScale
        val rows = max(1, ((height - 35) / 128).toInt())
        val lead = height >= 190
        val perPage = if (twin && lead) 1 + (rows - 1) * 2 else rows
        val count = (entries.size + perPage - 1) / perPage
        val page = model.libraryPage.coerceIn(0, count - 1)
        val start = page * perPage
        val visible = entries.subList(start, minOf(entries.size, start + perPage))
        Column(Modifier.fillMaxSize()) {
            Column(Modifier.weight(1f)) {
                var i = 0
                repeat(rows) { row ->
                    val featured = row == 0 && lead
                    val columns = if (twin && !featured && lead) 2 else 1
                    Row(Modifier.fillMaxWidth().weight(if (featured) 1.28f else 1f)) {
                        repeat(columns) { column ->
                            if (column == 1 && i < visible.size) {
                                Box(Modifier.padding(vertical = 14.dp).fillMaxHeight().width(1.dp).background(LocalInk.current.rule))
                            }
                            val cell = Modifier.fillMaxHeight().weight(1f)
                            if (i < visible.size) StoryCell(model, visible[i++], featured, cell)
                            else Spacer(cell)
                        }
                    }
                    if (row != rows - 1 && i < visible.size) Rule()
                }
            }
            PageControls(page, count) { model.libraryPage = (page + it).coerceIn(0, count - 1) }
        }
    }
}

@Composable
private fun StoryCell(model: ReaderViewModel, entry: Entry, lead: Boolean, modifier: Modifier) {
    val ink = LocalInk.current
    val story = entry.story
    val face = readingFace(model.library.settings.font)
    Column(
        modifier.press { model.open(story) }.padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Kicker(listOfNotNull(if (story.isStarred) "★" else null, story.source, story.dateLabel()).joinToString("  ·  "))
        Spacer(Modifier.height(5.dp))
        Text(story.title.ifBlank { "Untitled" }, color = ink.body, fontFamily = face,
            fontWeight = if (story.isRead) FontWeight.Normal else FontWeight.SemiBold,
            fontSize = if (lead) 29.sp else 20.sp, lineHeight = if (lead) 33.sp else 24.sp,
            maxLines = if (lead) 3 else 2, overflow = TextOverflow.Ellipsis)
        Spacer(Modifier.height(6.dp))
        val availability = when {
            entry.saving -> "Save queued"
            entry.offline -> "Offline"
            story.isBodyPruned || entry.emptyBody -> "Original only"
            !story.canDownload -> "Link"
            else -> "Online"
        }
        val progress = model.library.resume?.takeIf { it.entry.story.id == story.id }?.fraction
        Text(listOfNotNull(if (progress != null) "${(progress * 100).roundToInt()}% read"
            else if (story.isRead && !story.saved) "Read" else null,
            story.readingTime(model.library.settings), availability).joinToString("  ·  "),
            fontSize = 13.sp, color = ink.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Short finite lists use static pages in e-ink mode. */
@Composable
internal fun StaticRows(total: Int, rowHeight: Int, resetKey: Any, row: @Composable ColumnScope.(Int) -> Unit) {
    val scale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val fit = (maxHeight.value / (rowHeight * scale)).toInt()
        val size = if (fit >= total) max(1, total)
            else max(1, ((maxHeight - PageControlsHeight).value / (rowHeight * scale)).toInt())
        val count = max(1, (total + size - 1) / size)
        var page by remember(resetKey, count) { mutableIntStateOf(0) }
        Column(Modifier.fillMaxSize()) {
            Column(Modifier.weight(1f)) {
                for (i in page * size until minOf(total, (page + 1) * size)) row(i)
            }
            if (count > 1) PageControls(page, count) { page = (page + it).coerceIn(0, count - 1) }
        }
    }
}

@Composable
internal fun FeedPicker(model: ReaderViewModel) {
    var query by remember { mutableStateOf(model.search) }
    val entries = model.library.entries
    val feeds = remember(model.library.feeds, entries, query) {
        val counts = entries.filter { !it.story.saved }.groupingBy { it.story.feedKey }.eachCount()
        model.library.feeds.filter { it.feedKey in counts && it.title.contains(query, true) }
            .sortedBy { it.title.lowercase() }.map { it to counts[it.feedKey] }
    }
    fun search() { model.select(Shelf.ALL); model.search = query.trim() }
    Column(Modifier.fillMaxSize().padding(horizontal = 20.dp)) {
        Header("Feeds", model::back)
        Spacer(Modifier.height(16.dp))
        Input(query, "Search titles, authors or sources", change = { query = it }, submit = ::search)
        Action(if (query.isBlank()) "All stories" else "Search all stories", Modifier.fillMaxWidth(), onClick = ::search)
        Rule()
        StaticRows(feeds.size, 58, query) { index ->
            val (feed, count) = feeds[index]
            Row(Modifier.fillMaxWidth().height(56.dp).press { model.select(Shelf.ALL, feed.feedKey) },
                verticalAlignment = Alignment.CenterVertically) {
                Text(feed.title, Modifier.weight(1f), color = LocalInk.current.body, fontSize = 18.sp,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                Kicker(count.toString())
            }
            Rule()
        }
    }
}
