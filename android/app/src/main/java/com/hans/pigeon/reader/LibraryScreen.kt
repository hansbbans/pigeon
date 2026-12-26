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
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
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
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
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
internal fun LibraryMasthead(model: ReaderViewModel) {
    val home = model.panel == Panel.HOME
    val scale = LocalDensity.current.fontScale
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val side = (70 * scale).dp.coerceIn(maxWidth / 4, maxWidth / 3)
        Row(Modifier.fillMaxWidth().heightIn(min = if (home) 64.dp else 56.dp),
            verticalAlignment = Alignment.CenterVertically) {
            if (home) Action("Feeds", Modifier.width(side)) { model.openFeeds() }
            else Action(model.parentFolder?.let { "‹  $it" } ?: "‹  Home", Modifier.width(side), onClick = model::back)
            Text(if (home) "Pigeon" else model.destination.title(model.library), Modifier.weight(1f),
                color = LocalInk.current.body, fontFamily = readingFace(),
                fontSize = if (home) 36.sp else 28.sp, lineHeight = if (home) 44.sp else 34.sp,
                textAlign = TextAlign.Center, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Action("Settings", Modifier.width(side)) { model.show(Panel.SETTINGS) }
        }
    }
    Rule(heavy = true)
}

internal fun storyCount(count: Int) = if (count == 1) "1 story" else "$count stories"

@Composable
internal fun LibraryPage(model: ReaderViewModel, scroll: LazyListState) {
    val library = model.library
    val destination = model.destination
    val stories = remember(library.entries, library.feeds, library.forYou, destination,
        model.readFilter, model.savedTab, model.todayStart) {
        entriesFor(library, destination, model.readFilter, model.savedTab, model.todayStart)
    }
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        LibraryMasthead(model)
        LibraryFilters(model)
        LibraryStatus(model, stories)
        Rule()
        val resume = library.resume
        if (destination == Destination.Unread && resume != null && resume.entry.story.id != stories.firstOrNull()?.story?.id) {
            ContinueBanner(model, resume)
        }
        when {
            stories.isEmpty() -> EmptyLibrary(model)
            model.eInk -> PagedStories(model, stories)
            else -> LazyColumn(Modifier.fillMaxSize(), state = scroll) {
                itemsIndexed(stories, key = { _, entry -> entry.story.id }) { index, entry ->
                    StoryCell(model, entry, lead = index == 0, modifier = Modifier.fillMaxWidth())
                    Rule()
                }
            }
        }
    }
}

@Composable
private fun LibraryFilters(model: ReaderViewModel) {
    val destination = model.destination
    when {
        destination.supportsReadFilter() -> Row(Modifier.fillMaxWidth()) {
            for (filter in ReadFilter.entries) {
                Action(filter.label, Modifier.weight(1f), selected = model.readFilter == filter) {
                    model.setReadFilter(filter)
                }
            }
            if (destination is Destination.Folder) {
                Action("Feeds", Modifier.weight(1f)) { model.openFeeds(destination.name) }
            }
        }
        destination == Destination.ReadItLater -> Row(Modifier.fillMaxWidth()) {
            for (tab in SavedTab.entries) {
                val count = remember(tab, model.library.entries) { model.library.entries.count(tab::matches) }
                Action("${tab.label} ($count)", Modifier.weight(1f), selected = model.savedTab == tab) {
                    model.setSavedTab(tab)
                }
            }
        }
        destination is Destination.Search -> Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Kicker("Search  ·  ${destination.query}", Modifier.weight(1f))
            Action("Clear", onClick = model::openHome)
        }
        else -> return
    }
    Rule()
}

@Composable
internal fun ContinueBanner(model: ReaderViewModel, resume: ResumeStory) {
    val story = resume.entry.story
    val ink = LocalInk.current
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).press { model.open(story) }
        .padding(horizontal = 12.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 16.dp)) {
            Kicker("${(resume.fraction * 100).roundToInt()}% read  ·  ${story.displaySource()}")
            Text(story.title.ifBlank { "Untitled" }, fontFamily = readingFace(model.library.settings.font), color = ink.body,
                fontSize = 18.sp, lineHeight = 23.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Text("Continue", fontWeight = FontWeight.Bold, color = ink.body, fontSize = 15.sp)
    }
    Rule(heavy = true)
}

@Composable
private fun EmptyLibrary(model: ReaderViewModel) {
    val library = model.library
    val destination = model.destination
    val caughtUp = destination.supportsReadFilter() && model.readFilter == ReadFilter.UNREAD &&
        entriesFor(library, destination, ReadFilter.ALL, model.savedTab, model.todayStart).isNotEmpty()
    val message = when (destination) {
        Destination.ForYou -> when {
            caughtUp -> "You’re caught up in For You"
            model.forYouUnavailable -> "For You is unavailable right now"
            else -> "No For You picks yet"
        }
        Destination.Today -> if (caughtUp) "You’re caught up today" else "Nothing new today"
        Destination.ReadItLater -> if (model.savedTab == SavedTab.SAVED) "No saved articles" else "No archived saves"
        is Destination.Folder, is Destination.Feed -> if (caughtUp) "You’re caught up" else "No stories yet"
        is Destination.Search -> "No matching stories"
        Destination.Unread -> "You’re caught up"
        Destination.Starred -> "No starred stories"
        Destination.All -> "No stories yet"
    }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            val opening = library.entries.isEmpty() && model.progress != null
            Text(if (opening) "Opening your library…" else message, fontFamily = readingFace(),
                color = LocalInk.current.body, fontSize = 26.sp, lineHeight = 32.sp, textAlign = TextAlign.Center)
            if (opening) return@Column
            when {
                caughtUp -> Action(if (destination == Destination.ForYou) "Show all For You" else "Show read stories") {
                    model.setReadFilter(ReadFilter.ALL)
                }
                destination == Destination.ForYou ->
                    Action("Open Today") { model.openDestination(Destination.Today) }
                destination == Destination.ReadItLater && model.savedTab == SavedTab.SAVED -> {
                    Text("Items saved for Read It Later appear here.", Modifier.padding(top = 8.dp),
                        color = LocalInk.current.secondary, fontSize = 15.sp, textAlign = TextAlign.Center)
                    if (library.entries.any(SavedTab.ARCHIVE::matches)) {
                        Action("View archive") { model.setSavedTab(SavedTab.ARCHIVE) }
                    }
                }
                destination == Destination.ReadItLater -> Action("View saved") { model.setSavedTab(SavedTab.SAVED) }
                destination == Destination.Unread -> Action("See all stories") { model.openDestination(Destination.All) }
                destination != Destination.All -> Action("Back to Home", onClick = model::openHome)
            }
        }
    }
}

@Composable
internal fun lastSyncTime(lastSync: Long?): String? {
    val zone = ZoneId.systemDefault()
    return remember(lastSync, zone) {
        lastSync?.let { Instant.ofEpochMilli(it).atZone(zone).format(DateTimeFormatter.ofPattern("HH:mm")) }
    }
}

@Composable
internal fun SyncMessages(model: ReaderViewModel) {
    val status = when (model.status) {
        SyncStatus.CURRENT -> null
        SyncStatus.OFFLINE -> "Offline. Downloaded stories are available."
        SyncStatus.LOCAL_SETTINGS -> "Reading settings and positions stay here until the server update."
        SyncStatus.LOGIN -> "Your session expired. Sign in again in Settings."
        SyncStatus.RETRY -> "Could not finish syncing. Your changes are on this device."
    }
    if (status != null) Message(status)
    model.notice?.let { Message(it) { model.notice = null } }
}

@Composable
private fun LibraryStatus(model: ReaderViewModel, entries: List<Entry>) {
    val library = model.library
    val offline = remember(entries) { entries.count { it.offline } }
    val pending = library.queued
    val sync = lastSyncTime(library.lastSync)
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
        val summary = when {
            pending > 0 -> "$pending pending  ·  $offline offline"
            sync != null -> "${storyCount(entries.size)}  ·  $offline offline  ·  $sync"
            else -> "${storyCount(entries.size)}  ·  $offline offline"
        }
        Text(model.downloadProgress ?: model.progress ?: summary,
            Modifier.weight(1f), fontSize = 13.sp, lineHeight = 15.sp, color = LocalInk.current.secondary,
            maxLines = 2, overflow = TextOverflow.Ellipsis)
        Action(if (model.downloadProgress == null) "Download" else "Stop",
            enabled = model.downloadProgress != null || entries.any { it.needsDownload }) {
            model.download(entries)
        }
        Action("Sync", enabled = model.progress == null) { model.refresh() }
    }
    SyncMessages(model)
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
    val explanation = if (lead && model.destination == Destination.ForYou) {
        model.library.forYou.firstOrNull { it.storyId == story.id }?.explanation?.takeIf { it.isNotBlank() }
    } else null
    Column(
        modifier.press { model.open(story) }.padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Kicker(listOfNotNull(if (story.isStarred) "★" else null, story.displaySource(), story.dateLabel()).joinToString("  ·  "))
        Spacer(Modifier.height(5.dp))
        Text(story.title.ifBlank { "Untitled" }, color = ink.body, fontFamily = face,
            fontWeight = if (story.isRead) FontWeight.Normal else FontWeight.SemiBold,
            fontSize = if (lead) 29.sp else 20.sp, lineHeight = if (lead) 33.sp else 24.sp,
            maxLines = if (lead && explanation == null) 3 else 2, overflow = TextOverflow.Ellipsis)
        if (explanation != null) {
            Text(explanation, Modifier.padding(top = 4.dp), fontSize = 13.sp, lineHeight = 17.sp,
                color = ink.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Spacer(Modifier.height(6.dp))
        val availability = when {
            entry.saving -> "Save queued"
            entry.offline -> "Offline"
            story.saved && story.extractionState == "failed" -> "Original only"
            story.saved && story.extractionState != "done" -> "Preparing"
            story.isBodyPruned || entry.emptyBody -> "Original only"
            !story.canDownload -> "Link"
            else -> "Online"
        }
        val progress = model.library.resume?.takeIf { it.entry.story.id == story.id }?.fraction
        Text(listOfNotNull(if (progress != null) "${(progress * 100).roundToInt()}% read"
            else if (story.isRead && !story.saved) "Read" else null,
            story.readingTime(model.library.settings), availability).joinToString("  ·  "),
            fontSize = 13.sp, lineHeight = 17.sp, color = ink.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Short finite lists use static pages in e-ink mode. */
@Composable
internal fun StaticRows(total: Int, rowHeight: Dp, resetKey: Any, row: @Composable ColumnScope.(Int) -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val fit = (maxHeight / rowHeight).toInt()
        val size = if (fit >= total) max(1, total)
            else max(1, ((maxHeight - PageControlsHeight) / rowHeight).toInt())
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

private data class PickerRow(val title: String, val destination: Destination, val count: String, val badge: String? = null)

private fun pickerRows(library: Library, folder: String?): List<PickerRow> = buildList {
    if (folder == null) {
        for (group in buildFolders(library)) {
            val count = if (group.unreadCount > 0) "${group.unreadCount} unread" else "${group.totalCount} total"
            add(PickerRow(group.name, Destination.Folder(group.name), count, "Folder"))
        }
        val saves = library.entries.count(SavedTab.SAVED::matches)
        add(PickerRow("Read It Later", Destination.ReadItLater, "$saves saved", "View"))
    }
    val entries = library.entries.filterNot { it.story.saved }.groupBy { it.story.feedKey }
    val feeds = library.activeFeeds(folder).sortedWith(compareBy<Feed> { it.title.lowercase(Locale.ROOT) }
        .thenBy { it.title }.thenBy { it.feedKey })
    for (feed in feeds) {
        val stories = entries[feed.feedKey].orEmpty()
        val count = "${stories.count { !it.story.isRead }} unread  ·  ${stories.size} total"
        add(PickerRow(feed.title, Destination.Feed(feed.feedKey), count))
    }
}

@Composable
internal fun FeedPicker(model: ReaderViewModel) {
    val folder = model.feedPickerFolder
    val query = model.search.trim()
    val library = model.library
    val rows = remember(library.entries, library.feeds, folder) { pickerRows(library, folder) }
    val matches = remember(rows, query) {
        rows.filter { it.title.contains(query, true) || (it.destination == Destination.ReadItLater && "saved".contains(query, true)) }
    }
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    fun search() {
        focus.clearFocus()
        keyboard?.hide()
        model.openSearch(query)
    }
    val height = maxOf(56.dp, (32 * LocalDensity.current.fontScale + 18).dp)
    Column(Modifier.fillMaxSize().padding(horizontal = 20.dp)) {
        Header(folder ?: "Feeds & Folders", model::back)
        Spacer(Modifier.height(16.dp))
        Input(model.search, "Search titles, authors or sources", change = { model.search = it }, submit = ::search)
        if (folder == null) {
            Action(if (query.isBlank()) "All stories" else "Search all stories", Modifier.fillMaxWidth(), onClick = ::search)
        } else {
            Row(Modifier.fillMaxWidth()) {
                Action("All stories in $folder", Modifier.weight(1f)) {
                    model.openDestination(Destination.Folder(folder), filter = ReadFilter.ALL)
                }
                Action("Show all feeds", Modifier.weight(1f)) { model.openFeeds() }
            }
        }
        Rule()
        if (matches.isEmpty()) {
            Message("No matching feeds or folders.")
        } else StaticRows(matches.size, height + 1.dp, folder to query) { index ->
            val row = matches[index]
            Row(Modifier.fillMaxWidth().height(height).press {
                model.openDestination(row.destination, fromFolder = folder)
            }, verticalAlignment = Alignment.CenterVertically) {
                row.badge?.let { Kicker(it, Modifier.padding(end = 12.dp)) }
                Text(row.title, Modifier.weight(1f), color = LocalInk.current.body, fontSize = 18.sp,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(row.count, Modifier.padding(start = 8.dp), color = LocalInk.current.secondary, fontSize = 13.sp,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Rule()
        }
    }
}
