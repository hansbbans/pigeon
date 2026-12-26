package com.hans.pigeon.reader

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.dp
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

@Composable
internal fun FollowedStoriesPage(model: ReaderViewModel, api: ReaderApi) {
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    var adding by rememberSaveable { mutableStateOf(false) }
    val scroll = rememberLazyListState()
    fun back() {
        selected = null
        adding = false
    }
    BackHandler(enabled = adding || selected != null, onBack = ::back)
    val id = selected
    when {
        id != null -> key(id) { Timeline(model, api, id, ::back) }
        adding -> FollowForm(model, api, ::back) {
            adding = false
            selected = it.id
        }
        else -> {
            val state = rememberEditorialState(model, api) { client, _ -> client.followedStories() }
            EditorialList("Stories", state, scroll = scroll, controls = {
                Action("Follow a story", Modifier.fillMaxWidth(), outlined = true) { adding = true }
            }) { page ->
                if (page.stories.isEmpty()) item {
                    EditorialEmpty("No stories followed yet", "Follow a topic to see how coverage changes across your feeds.", model)
                }
                items(page.stories, key = { it.id }) { story ->
                    Column(Modifier.fillMaxWidth().press { selected = story.id }.padding(vertical = 16.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Kicker("${story.status}  ·  ${storyCadences[story.cadence] ?: story.cadence}")
                        EditorialHeadline(story.title, model)
                        EditorialNote("${story.newUpdatesCount ?: 0} new  ·  ${story.totalMatchesCount ?: 0} matches  ›")
                        if (story.weeklyDigestReady == true) EditorialNote("Weekly edition ready")
                    }
                    Rule()
                }
            }
        }
    }
}

@Composable
private fun FollowForm(
    model: ReaderViewModel, api: ReaderApi, back: () -> Unit, created: (FollowedStory) -> Unit,
) {
    var title by rememberSaveable { mutableStateOf("") }
    var terms by rememberSaveable { mutableStateOf("") }
    var cadence by rememberSaveable { mutableStateOf("material_changes") }
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val state = remember(model, api) { EditorialState(model, api, scope) { _, _ -> Unit } }
    val draft = FollowStory.from(title, terms, cadence)
    Header("Follow a story", back)
    state.progress?.let { Message(it) }
    state.error?.let { Message(it) { state.error = null } }
    LazyColumn(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Kicker("Story title", Modifier.padding(vertical = 10.dp))
            Input(title, "Story title", change = { if (!state.busy) title = it }, submit = { focus.clearFocus() })
            EditorialNote("Use 3–120 characters.")
        }
        item {
            Kicker("Keywords", Modifier.padding(bottom = 10.dp))
            Input(terms, "Keywords", change = { if (!state.busy) terms = it }, submit = { focus.clearFocus() })
            EditorialNote("Separate up to 10 keywords with commas. Use 2–60 characters each, or leave blank for automatic matching.")
        }
        item { CadencePicker(cadence, !state.busy) { cadence = it } }
        item {
            Action("Follow story", Modifier.fillMaxWidth(), selected = draft != null, outlined = true,
                enabled = draft != null && !state.busy) {
                if (draft != null) {
                    focus.clearFocus()
                    state.request("Following story…", { it.followStory(draft) }, created)
                }
            }
        }
    }
}

@Composable
private fun CadencePicker(cadence: String, enabled: Boolean, choose: (String) -> Unit) {
    Kicker("Updates", Modifier.padding(vertical = 8.dp))
    storyCadences.entries.chunked(2).forEach { pair ->
        Row(Modifier.fillMaxWidth()) {
            pair.forEach { (key, label) ->
                Action(label, Modifier.weight(1f), selected = cadence == key, enabled = enabled) {
                    if (key != cadence) choose(key)
                }
            }
        }
    }
}

@Composable
private fun Timeline(model: ReaderViewModel, api: ReaderApi, id: String, back: () -> Unit) {
    val state = rememberEditorialState(model, api) { client, _ -> client.storyTimeline(id) }
    var showRecaps by rememberSaveable { mutableStateOf(false) }
    var managing by rememberSaveable { mutableStateOf(false) }
    var deleting by remember { mutableStateOf(false) }
    fun update(change: StoryUpdate) {
        state.request("Updating story…", { it.updateStory(id, change) }) { state.load() }
    }
    EditorialList("Timeline", state, back) { timeline ->
        val story = timeline.story
        item {
            Column(Modifier.fillMaxWidth().padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Kicker("${story.status}  ·  ${timeline.sourcesCount} sources")
                EditorialHeadline(story.title, model, lead = true)
                EditorialNote(story.keywords.joinToString("  ·  "))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Action(if (managing) "Done" else "Manage", Modifier.weight(1f), outlined = true) {
                        managing = !managing
                        deleting = false
                    }
                    val hasNew = timeline.events.any { it.isNew }
                    Action(if (hasNew) "Mark caught up" else "Caught up", Modifier.weight(1f), selected = hasNew,
                        enabled = hasNew && !state.busy) { update(StoryUpdate(markViewed = true)) }
                }
                if (managing) {
                    CadencePicker(story.cadence, !state.busy) { update(StoryUpdate(cadence = it)) }
                    Row(Modifier.fillMaxWidth()) {
                        val active = story.status == "active"
                        Action(if (active) "Pause" else "Resume", Modifier.weight(1f), enabled = !state.busy) {
                            update(StoryUpdate(status = if (active) "paused" else "active"))
                        }
                        if (story.status != "resolved") {
                            Action("Resolve", Modifier.weight(1f), enabled = !state.busy) {
                                update(StoryUpdate(status = "resolved"))
                            }
                        }
                        Action("Delete", Modifier.weight(1f), enabled = !state.busy) { deleting = true }
                    }
                    if (deleting) {
                        EditorialNote("Delete this timeline on all devices? The articles will stay in your library.")
                        Row(Modifier.fillMaxWidth()) {
                            Action("Cancel", Modifier.weight(1f), enabled = !state.busy) { deleting = false }
                            Action("Delete timeline", Modifier.weight(1f), outlined = true, enabled = !state.busy) {
                                state.request("Deleting timeline…", { it.deleteStory(id) }) { back() }
                            }
                        }
                    }
                }
            }
            Rule(heavy = true)
        }
        if (timeline.openQuestions.isNotEmpty()) {
            item { Kicker("Open questions", Modifier.padding(top = 14.dp)) }
            items(timeline.openQuestions) { question ->
                Column(Modifier.fillMaxWidth().heightIn(min = 48.dp).press { state.open(question.itemId) }
                    .padding(vertical = 10.dp)) {
                    EditorialNote(question.text)
                    Kicker("${question.source}  ›")
                }
                Rule()
            }
        }
        if (timeline.recapCount > 0) item {
            Action(if (showRecaps) "Hide recaps" else "Show recaps (${timeline.recapCount})",
                Modifier.fillMaxWidth(), selected = showRecaps) { showRecaps = !showRecaps }
        }
        val events = timeline.visibleEvents(showRecaps)
        if (events.isEmpty()) item {
            EditorialEmpty("No updates yet", "New coverage from your feeds will appear here.", model)
        }
        items(events, key = { it.itemId }) { event ->
            val day = parseTimestamp(event.receivedAt)?.atZone(ZoneId.systemDefault())
                ?.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM)) ?: event.receivedAt.take(10)
            Column(Modifier.fillMaxWidth().press { state.open(event.itemId) }.padding(vertical = 14.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Kicker(listOfNotNull(if (event.isNew) "New" else null, event.milestoneKind, day).joinToString("  ·  "))
                EditorialHeadline(event.title, model)
                EditorialNote(event.source)
                event.keyExcerpt?.takeIf { it.isNotBlank() }?.let { EditorialNote(it) }
            }
            Rule()
        }
    }
}
