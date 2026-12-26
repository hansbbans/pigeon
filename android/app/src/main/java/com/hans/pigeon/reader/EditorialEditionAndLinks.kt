package com.hans.pigeon.reader

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

@Composable
internal fun EditionPage(model: ReaderViewModel, api: ReaderApi) {
    var budget by rememberSaveable { mutableIntStateOf(15) }
    val entries = model.library.entries
    val byId = remember(entries) { entries.associateBy { it.story.id } }
    val minutes = budget
    key(minutes) {
        val state = rememberEditorialState(model, api) { client, refresh -> client.edition(minutes, refresh) }
        EditorialList("Daily Edition", state, controls = {
            EditorialChoices(listOf(5, 15, 30), budget, "min") { budget = it }
        }) { edition ->
            val sections = edition.sections
            val read = sections.core.count { byId[it.id]?.story?.isRead ?: it.isRead }
            val caughtUp = edition.completedAt != null ||
                (if (read == edition.completedCount) edition.isCaughtUp else read == edition.totalCount)
            item {
                Column(Modifier.fillMaxWidth().padding(vertical = 14.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Kicker(edition.dateline())
                    EditorialNote("${edition.totalNewArticles} new articles from ${edition.totalSources} publications")
                    if (edition.totalCount > 0) {
                        EditorialNote("$read of ${edition.totalCount} read  ·  ${edition.estimatedMinutes} min")
                        if (caughtUp) EditorialHeadline("You’re caught up", model)
                    }
                }
                Rule(heavy = true)
                if (edition.totalCount == 0) {
                    EditorialEmpty("No picks for this edition", "Try a longer reading time or refresh when more articles arrive.", model)
                }
            }
            fun LazyListScope.section(title: String, picks: List<RecommendationItem>, lead: Boolean = false, later: Boolean = false) {
                if (picks.isEmpty()) return
                item { Kicker(title, Modifier.padding(top = 16.dp)) }
                items(picks, key = { it.id }) { pick ->
                    val article = byId[pick.id]?.story ?: pick.toStory()
                    Column(Modifier.fillMaxWidth().press { state.open(pick.id) }.padding(vertical = 12.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        EditorialHeadline(pick.title, model, lead)
                        EditorialNote(listOfNotNull(pick.source, pick.estimatedMinutes?.let { "$it min" },
                            if (article.isRead) "Read" else null).joinToString("  ·  "))
                        pick.explanation?.takeIf { it.isNotBlank() }?.let { EditorialNote(it) }
                    }
                    pick.discovery?.coverage.orEmpty().forEach { other ->
                        Action("Also covered by ${other.source}  ›", Modifier.fillMaxWidth()) { state.open(other.id) }
                    }
                    if (later) {
                        val url = article.originalLink()
                        if (url == null) EditorialNote("No original link to save.")
                        else SaveAction(state, url, article.title, Modifier.fillMaxWidth())
                    }
                    Rule()
                }
            }
            section("The big story", listOfNotNull(sections.lead), lead = true)
            section("Worth knowing", sections.worthKnowing)
            section("Something unexpected", listOfNotNull(sections.unexpected))
            if (edition.totalCount > 0 && !caughtUp) {
                item {
                    Action("Finish edition", Modifier.fillMaxWidth().padding(vertical = 12.dp),
                        selected = true, enabled = !state.busy) {
                        state.request("Finishing edition…", { it.completeEdition(edition.date, edition.budgetMinutes) },
                            state::replace)
                    }
                }
            }
            section("For later", sections.forLater, later = true)
        }
    }
}

@Composable
internal fun LinksPage(model: ReaderViewModel, api: ReaderApi, link: (String) -> Unit) {
    var days by rememberSaveable { mutableIntStateOf(14) }
    val window = days
    key(window) {
        val state = rememberEditorialState(model, api) { client, _ -> client.bestLinks(window) }
        var expanded by rememberSaveable { mutableStateOf<String?>(null) }
        EditorialList("Best Links", state, controls = {
            EditorialChoices(listOf(7, 14, 30), days, "days") { days = it }
        }) { page ->
            if (page.links.isEmpty()) item {
                EditorialEmpty("No shared links", "Links appear here when two or more publications recommend them. Try a longer time period.", model)
            }
            items(page.links, key = { it.canonicalUrl }) { item ->
                val url = safeLink(item.url)
                Column(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Kicker(item.domain)
                    EditorialHeadline(item.title, model)
                    EditorialNote("${item.recommendationCount} publications  ·  First linked by ${item.firstLinkedBy.source}")
                    if (url == null) EditorialNote("No web link available.")
                    else Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        SaveAction(state, url, item.title, Modifier.weight(1f), item.isSaved)
                        Action("Open link ↗", Modifier.weight(1f), outlined = true) { link(url) }
                    }
                    if (item.citations.isNotEmpty()) {
                        val open = expanded == item.canonicalUrl
                        Action(if (open) "Hide citations" else "What writers said (${item.citations.size})",
                            Modifier.fillMaxWidth()) { expanded = if (open) null else item.canonicalUrl }
                        if (open) item.citations.forEach { citation ->
                            Rule()
                            Column(Modifier.fillMaxWidth().heightIn(min = 48.dp).press { state.open(citation.itemId) }
                                .padding(vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Kicker(citation.source)
                                citation.contextSnippet?.takeIf { it.isNotBlank() }?.let { EditorialNote("“$it”") }
                                EditorialNote("${citation.itemTitle}  ›")
                            }
                        }
                    }
                }
                Rule(heavy = true)
            }
        }
    }
}

@Composable
private fun SaveAction(
    state: EditorialState<*>, url: String, title: String, modifier: Modifier, alreadySaved: Boolean = false,
) {
    val entries = state.model.library.entries
    val inLibrary = remember(entries, url) {
        entries.any { it.story.saved && it.story.originalURL == url }
    }
    val saved = alreadySaved || url in state.saved || inLibrary
    val canSave = url.length <= 2048
    Action(when { saved -> "Saved"; !canSave -> "Too long to save"; else -> "Save" },
        modifier, outlined = true, selected = saved, enabled = !saved && canSave && !state.busy,
        description = if (saved) "Saved $title" else "Save $title") { state.save(url, title) }
}
