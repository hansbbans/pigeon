package com.hans.pigeon.reader

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.FlingBehavior
import androidx.compose.foundation.gestures.ScrollScope
import androidx.compose.foundation.gestures.ScrollableDefaults
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.text.NumberFormat
import java.util.Locale

internal object NoFling : FlingBehavior {
    override suspend fun ScrollScope.performFling(initialVelocity: Float) = 0f
}

@Composable
internal fun HomePage(model: ReaderViewModel, scroll: LazyListState, onCollapse: (() -> Unit)?) {
    val library = model.library
    val data = remember(library.entries, library.feeds, library.forYou, model.todayStart) {
        sidebarData(library, model.todayStart)
    }
    // Null means the first folder opens when the initial sync arrives. An
    // explicitly empty list means the reader has closed all folders.
    var opened by rememberSaveable { mutableStateOf<List<String>?>(null) }
    val expanded = opened ?: listOfNotNull(data.folders.firstOrNull()?.name)
    val ink = LocalInk.current
    val compact = onCollapse == null
    val paper = if (compact || model.eInk) ink.paper else ink.secondary.copy(alpha = .08f).compositeOver(ink.paper)
    val selected = model.destination.takeIf { model.panel == Panel.LIBRARY }
    val editorial = model.editorialView.takeIf { model.panel == Panel.EDITORIAL }
    Column(Modifier.fillMaxSize().background(paper)) {
        SidebarToolbar(model, onCollapse, selected == Destination.All)
        LazyColumn(
            modifier = Modifier.fillMaxSize().testTag("Sidebar"),
            state = scroll,
            contentPadding = PaddingValues(start = 6.dp, end = 6.dp, bottom = 16.dp),
            overscrollEffect = null,
            flingBehavior = if (model.eInk) NoFling else ScrollableDefaults.flingBehavior(),
        ) {
            if (compact) {
                item("status") {
                    Column(Modifier.padding(horizontal = 10.dp)) {
                        SyncLine(model)
                        library.resume?.let { ContinueBanner(model, it) }
                    }
                }
            }
            item("views") { SidebarHeading("Views") }
            fun view(target: Destination, icon: SidebarGlyph, count: Int) {
                val title = target.title(library)
                item("view:$title") {
                    SidebarRow(title, count, selected == target, icon = icon) { model.openDestination(target) }
                }
            }
            fun feature(target: EditorialView, title: String, icon: SidebarGlyph) {
                item("feature:$title") {
                    SidebarRow(title, null, editorial == target, icon = icon, accent = true) {
                        model.openEditorial(target)
                    }
                }
            }
            view(Destination.ForYou, SidebarGlyph.PICKS, data.forYou)
            view(Destination.Unread, SidebarGlyph.UNREAD, data.unread)
            view(Destination.Starred, SidebarGlyph.STAR, data.starred)
            view(Destination.ReadItLater, SidebarGlyph.BOOKMARK, data.saved)
            view(Destination.Today, SidebarGlyph.CALENDAR, data.today)
            view(Destination.LastSevenDays, SidebarGlyph.WEEK, data.lastSevenDays)
            feature(EditorialView.EDITION, "Daily Edition", SidebarGlyph.NEWSPAPER)
            feature(EditorialView.LINKS, "Best Links", SidebarGlyph.LINKS)
            feature(EditorialView.STORIES, "Stories", SidebarGlyph.STORIES)

            if (data.folders.isNotEmpty()) item("folders") { SidebarHeading("Folders") }
            for (folder in data.folders) {
                val name = folder.name
                val isOpen = name in expanded
                val target = Destination.Folder(name)
                item("folder:$name") {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        SidebarButton(
                            if (isOpen) "Collapse $name" else "Expand $name",
                            if (isOpen) SidebarGlyph.DOWN else SidebarGlyph.RIGHT,
                        ) {
                            opened = if (isOpen) expanded - name else expanded + name
                        }
                        SidebarRow(name, folder.unread, selected == target, tag = "Sidebar folder $name") {
                            model.openDestination(target)
                        }
                    }
                }
                if (isOpen) feedRows(folder.feeds, name, data, model, selected)
            }
            if (data.unfiled.isNotEmpty()) {
                item("unfiled") { SidebarHeading(if (data.folders.isEmpty()) "Feeds" else "Unfiled") }
                feedRows(data.unfiled, null, data, model, selected)
            } else if (data.folders.isEmpty() && model.progress == null) {
                item("empty") {
                    SidebarHeading("Feeds")
                    Text("No feeds yet", Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                        fontSize = 15.sp, color = LocalInk.current.secondary)
                }
            }
        }
    }
}

private fun LazyListScope.feedRows(
    feeds: List<Feed>, folder: String?, data: SidebarData, model: ReaderViewModel, selected: Destination?,
) {
    // Folder length disambiguates names and feed keys containing delimiters.
    items(feeds, key = { "feed:${folder?.length}:$folder:${it.feedKey}" }, contentType = { "feed" }) { feed ->
        val target = Destination.Feed(feed.feedKey)
        SidebarRow(
            feed.title.ifBlank { feed.feedKey }, data.unreadByFeed[feed.feedKey] ?: 0,
            selected == target && (model.parentFolder == null || model.parentFolder == folder),
            tag = "Sidebar feed ${feed.feedKey}", feed = feed, nested = folder != null,
        ) { model.openDestination(target, fromFolder = folder) }
    }
}

@Composable
private fun SidebarToolbar(model: ReaderViewModel, onCollapse: (() -> Unit)?, allSelected: Boolean) {
    Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 8.dp),
        horizontalArrangement = Arrangement.End, verticalAlignment = Alignment.CenterVertically) {
        if (onCollapse == null) {
            Text("Pigeon", Modifier.weight(1f).padding(start = 8.dp), fontFamily = readingFace(),
                color = LocalInk.current.body, fontSize = 29.sp, lineHeight = 36.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        SidebarButton("All Stories", SidebarGlyph.GRID, allSelected) { model.openDestination(Destination.All) }
        SidebarButton("Feeds", SidebarGlyph.SEARCH) { model.openFeeds() }
        SidebarButton("Settings", SidebarGlyph.SETTINGS) { model.show(Panel.SETTINGS) }
        if (onCollapse != null) SidebarButton("Collapse sidebar", SidebarGlyph.SIDEBAR, onClick = onCollapse)
    }
    if (onCollapse == null) Rule(heavy = true)
}

@Composable
private fun SidebarButton(label: String, icon: SidebarGlyph, active: Boolean = false, onClick: () -> Unit) {
    val ink = LocalInk.current
    Box(Modifier.size(48.dp).background(if (active) ink.body else Color.Transparent, RoundedCornerShape(10.dp))
        .semantics { contentDescription = label; if (active) selected = true }.press(onClick = onClick),
        contentAlignment = Alignment.Center) {
        SidebarIcon(icon, if (active) ink.paper else ink.body)
    }
}

@Composable
private fun SidebarHeading(title: String) {
    Kicker(title, Modifier.semantics { heading() }.padding(start = 12.dp, top = 18.dp, bottom = 4.dp))
}

@Composable
private fun SidebarRow(
    title: String, count: Int?, active: Boolean, tag: String = "Sidebar $title",
    icon: SidebarGlyph? = null, accent: Boolean = false, feed: Feed? = null, nested: Boolean = false,
    onClick: () -> Unit,
) {
    val ink = LocalInk.current
    val body = if (active) ink.paper else ink.body
    val secondary = if (active) ink.paper else ink.secondary
    val largeText = LocalDensity.current.fontScale > 1.15f
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag(tag).semantics { selected = active }
        .background(if (active) ink.body else Color.Transparent, RoundedCornerShape(10.dp))
        .press(onClick = onClick)
        .padding(start = when { nested -> 44.dp; icon != null || feed != null -> 12.dp; else -> 0.dp },
            end = 12.dp, top = 5.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (icon != null) SidebarIcon(icon, if (accent && !active) ink.link else secondary)
        if (feed != null) SidebarFeedIcon(feed, body)
        Text(title, Modifier.weight(1f), color = body, fontSize = 16.sp, lineHeight = 21.sp,
            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = if (largeText) 2 else 1, overflow = TextOverflow.Ellipsis)
        if (count != null && count > 0) {
            val locale = Locale.getDefault()
            val formatted = remember(count, locale) { NumberFormat.getIntegerInstance(locale).format(count) }
            Text(formatted, color = secondary, fontSize = 14.sp, lineHeight = 19.sp, maxLines = 1)
        }
    }
}
