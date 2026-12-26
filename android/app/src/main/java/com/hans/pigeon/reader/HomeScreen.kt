package com.hans.pigeon.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

private val tileGap = 10.dp
private data class ViewTile(val destination: Destination, val detail: String)
private data class HomeViews(val todayUnread: Int, val tiles: List<ViewTile>)

private fun homeViews(library: Library, todayStart: Instant): HomeViews {
    val entries = library.entries
    val picks = library.rankedEntries().count { !it.story.isRead }
    val today = entries.filter { it.story.isFromToday(todayStart) }
    val todayUnread = today.count { !it.story.isRead }
    val saved = entries.count(SavedTab.SAVED::matches)
    val archived = entries.count(SavedTab.ARCHIVE::matches)
    val unread = entries.count { !it.story.saved && !it.story.isRead }
    val starred = entries.count { it.story.isStarred }
    val all = entries.count { !it.story.saved }
    return HomeViews(todayUnread, listOf(
        ViewTile(Destination.ForYou, when (picks) {
            0 -> "Ranked picks"
            1 -> "1 pick"
            else -> "$picks picks"
        }),
        ViewTile(Destination.Today, when {
            todayUnread > 0 -> "$todayUnread unread"
            today.isNotEmpty() -> "${today.size} today"
            else -> "Caught up"
        }),
        ViewTile(Destination.ReadItLater, when {
            saved > 0 -> "$saved saved"
            archived > 0 -> "$archived archived"
            else -> "Saved articles"
        }),
        ViewTile(Destination.Unread, "$unread unread"),
        ViewTile(Destination.Starred, "$starred starred"),
        ViewTile(Destination.All, storyCount(all)),
    ))
}

@Composable
internal fun HomePage(model: ReaderViewModel, scroll: LazyListState) {
    val library = model.library
    val views = remember(library.entries, library.forYou, model.todayStart) { homeViews(library, model.todayStart) }
    val folders = remember(library.entries, library.feeds) { buildFolders(library) }
    val scale = LocalDensity.current.fontScale
    BoxWithConstraints(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        val viewColumns = when {
            maxWidth >= (540 * scale).dp -> 3
            maxWidth >= (320 * scale).dp -> 2
            else -> 1
        }
        val folderColumns = if (maxWidth >= (420 * scale).dp) 2 else 1
        val viewRows = views.tiles.chunked(viewColumns)
        val folderRows = remember(folders, folderColumns) { folders.chunked(folderColumns) }
        val viewHeight = maxOf(68.dp, (44 * scale + 24).dp)
        val folderHeight = (76 * scale + 32).dp
        if (model.eInk) {
            Column(Modifier.fillMaxSize()) {
                HomeHeader(model, views.todayUnread)
                BoxWithConstraints(Modifier.weight(1f)) {
                    val gridHeight = (viewHeight + tileGap) * viewRows.size - tileGap
                    if (maxHeight < gridHeight + 48.dp) {
                        // Keep every view reachable at large system text sizes and in short windows.
                        Column(Modifier.fillMaxSize()) {
                            Box(Modifier.weight(1f)) {
                                StaticRows(viewRows.size, viewHeight + tileGap, viewColumns) { index ->
                                    ViewRow(model, viewRows[index], viewColumns, viewHeight)
                                    Spacer(Modifier.height(tileGap))
                                }
                            }
                            BrowseFolders(model, folders.size)
                        }
                    } else {
                        Column(Modifier.fillMaxSize()) {
                            Column(verticalArrangement = Arrangement.spacedBy(tileGap)) {
                                viewRows.forEach { ViewRow(model, it, viewColumns, viewHeight) }
                            }
                            FolderPages(model, folderRows, folderColumns, folderHeight)
                        }
                    }
                }
            }
        } else {
            LazyColumn(Modifier.fillMaxSize(), state = scroll) {
                item {
                    HomeHeader(model, views.todayUnread)
                    Column(verticalArrangement = Arrangement.spacedBy(tileGap)) {
                        viewRows.forEach { ViewRow(model, it, viewColumns, viewHeight) }
                    }
                    FolderHeader(model)
                    if (folders.isEmpty()) EmptyFolders(model)
                }
                items(folderRows) { row ->
                    FolderRow(model, row, folderColumns, folderHeight)
                    Spacer(Modifier.height(tileGap))
                }
            }
        }
    }
}

@Composable
private fun HomeHeader(model: ReaderViewModel, todayUnread: Int) {
    val ink = LocalInk.current
    val zone = ZoneId.systemDefault()
    val locale = Locale.getDefault()
    val date = remember(model.todayStart, zone, locale) {
        model.todayStart.atZone(zone).format(DateTimeFormatter.ofPattern("EEE, MMM d", locale))
    }
    val pending = model.library.queued
    val sync = lastSyncTime(model.library.lastSync)
    val summary = model.downloadProgress ?: model.progress ?: when {
        pending > 0 -> "$pending pending"
        sync != null -> "Synced $sync"
        else -> null
    }
    LibraryMasthead(model)
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Kicker(if (todayUnread > 0) "$date  ·  $todayUnread new" else date, Modifier.weight(1.4f))
        if (summary != null) {
            Text(summary, Modifier.weight(1f).padding(end = 8.dp), fontSize = 13.sp, lineHeight = 17.sp,
                textAlign = TextAlign.End, color = ink.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Action("Sync", enabled = model.progress == null) { model.refresh() }
    }
    Rule()
    SyncMessages(model)
    model.library.resume?.let { ContinueBanner(model, it) }
    Kicker("Views", Modifier.padding(top = 18.dp, bottom = 10.dp))
}

@Composable
private fun ViewRow(model: ReaderViewModel, tiles: List<ViewTile>, columns: Int, height: Dp) {
    val ink = LocalInk.current
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(tileGap)) {
        for (tile in tiles) {
            Column(Modifier.weight(1f).height(height).border(1.dp, ink.rule)
                .press { model.openDestination(tile.destination) }.padding(horizontal = 12.dp),
                verticalArrangement = Arrangement.Center) {
                Text(tile.destination.title(model.library), fontWeight = FontWeight.Bold, fontSize = 17.sp,
                    lineHeight = 22.sp, color = ink.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(tile.detail, fontSize = 13.sp, lineHeight = 18.sp, color = ink.secondary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        repeat(columns - tiles.size) { Spacer(Modifier.weight(1f)) }
    }
}

@Composable
private fun FolderHeader(model: ReaderViewModel) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
        Kicker("Folders", Modifier.weight(1f))
        Action("All feeds ›") { model.openFeeds() }
    }
}

@Composable
private fun EmptyFolders(model: ReaderViewModel) {
    Text("Folders from Pigeon appear here.", color = LocalInk.current.secondary, fontSize = 15.sp)
    Action("Browse all feeds") { model.openFeeds() }
}

@Composable
private fun BrowseFolders(model: ReaderViewModel, count: Int) {
    Action(if (count == 0) "Browse all feeds" else "Browse folders ($count)", Modifier.fillMaxWidth()) {
        model.openFeeds()
    }
}

@Composable
private fun FolderPages(model: ReaderViewModel, rows: List<List<FolderSummary>>, columns: Int, height: Dp) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val space = maxHeight - 56.dp
        val allFit = (height + tileGap) * rows.size - tileGap <= space
        val size = if (allFit) rows.size else ((space - PageControlsHeight + tileGap) / (height + tileGap)).toInt()
        when {
            rows.isEmpty() && space >= 80.dp -> Column { FolderHeader(model); EmptyFolders(model) }
            size < 1 -> BrowseFolders(model, rows.sumOf { it.size })
            else -> {
                val count = (rows.size + size - 1) / size
                val page = model.homePage.coerceIn(0, count - 1)
                Column(Modifier.fillMaxSize()) {
                    FolderHeader(model)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(tileGap)) {
                        for (i in page * size until minOf(rows.size, (page + 1) * size)) {
                            FolderRow(model, rows[i], columns, height)
                        }
                    }
                    if (count > 1) PageControls(page, count) { model.homePage = (page + it).coerceIn(0, count - 1) }
                }
            }
        }
    }
}

@Composable
private fun FolderRow(model: ReaderViewModel, folders: List<FolderSummary>, columns: Int, height: Dp) {
    val ink = LocalInk.current
    val face = readingFace(model.library.settings.font)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(tileGap)) {
        for (folder in folders) {
            Column(Modifier.weight(1f).height(height).border(1.dp, ink.rule)
                .press { model.openDestination(Destination.Folder(folder.name)) }) {
                Box(Modifier.fillMaxWidth().height(3.dp).background(ink.body))
                Column(Modifier.padding(horizontal = 12.dp, vertical = 11.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Kicker(folder.name, Modifier.weight(1f).padding(end = 8.dp))
                        Text(if (folder.unreadCount > 0) "${folder.unreadCount} unread" else "Caught up",
                            fontSize = 13.sp, lineHeight = 17.sp, color = ink.secondary)
                    }
                    Spacer(Modifier.height(7.dp))
                    if (folder.latestHeadline != null) {
                        Text(folder.latestHeadline, fontFamily = face, fontSize = 20.sp, lineHeight = 24.sp,
                            color = ink.body, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    } else {
                        Text(folder.feedTitles.joinToString(", "), fontSize = 15.sp, lineHeight = 20.sp,
                            color = ink.secondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                }
            }
        }
        repeat(columns - folders.size) { Spacer(Modifier.weight(1f)) }
    }
}
