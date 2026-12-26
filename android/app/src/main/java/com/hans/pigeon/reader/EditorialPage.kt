package com.hans.pigeon.reader

import androidx.compose.foundation.gestures.ScrollableDefaults
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal enum class EditorialView { EDITION, LINKS, STORIES }

@Composable
internal fun EditorialPage(view: EditorialView, model: ReaderViewModel, link: (String) -> Unit) {
    val api = model.editorialApi
    Column(Modifier.fillMaxSize().imePadding().padding(horizontal = 16.dp)) {
        if (api == null) {
            Header("Pigeon", model::back)
            Message("Sign in again in Settings to read this section.")
        } else key(view, api) {
            when (view) {
                EditorialView.EDITION -> EditionPage(model, api)
                EditorialView.LINKS -> LinksPage(model, api, link)
                EditorialView.STORIES -> FollowedStoriesPage(model, api)
            }
        }
    }
}

/** One request at a time per visible pane. All results belong to the login that started the request. */
internal class EditorialState<T>(
    val model: ReaderViewModel,
    private val api: ReaderApi,
    private val scope: CoroutineScope,
    private val fetch: (ReaderApi, Boolean) -> T,
) {
    var value by mutableStateOf<T?>(null)
        private set
    var progress by mutableStateOf<String?>(null)
        private set
    var error by mutableStateOf<String?>(null)
    var saved by mutableStateOf(emptySet<String>())
        private set
    val busy get() = progress != null

    fun load(refresh: Boolean = false) {
        request("Loading…", { fetch(it, refresh) }) { value = it }
    }

    fun replace(next: T) { value = next }

    fun <R> request(message: String, operation: (ReaderApi) -> R, done: (R) -> Unit) {
        if (busy || model.editorialApi !== api) return
        progress = message
        error = null
        scope.launch {
            try {
                val result = withContext(Dispatchers.IO) { operation(api) }
                progress = null
                if (model.editorialApi === api) done(result)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                progress = null
                if (model.editorialApi !== api) return@launch
                error = when {
                    e is ApiError && (e.status == 401 || e.status == 403) -> {
                        model.editorialLoginRequired()
                        "Sign in again in Settings to continue."
                    }
                    e is ApiError && e.status == 400 -> "Pigeon could not accept these details. Check them and try again."
                    e is ApiError && e.status == 404 -> "This item is no longer available. Go back or reload."
                    e is ApiError -> "Pigeon is unavailable right now. Try again in a moment."
                    e is IOException -> "Could not connect to Pigeon. Check your connection and try again."
                    else -> "Could not read the response from Pigeon. Try again."
                }
            }
        }
    }

    fun open(id: String) {
        if (busy) return
        val local = model.library.entries.firstOrNull { it.story.id == id }
        if (local != null) return model.open(local.story)
        // Citations and timeline entries can be older than the library snapshot.
        request("Opening article…", { it.bodies(listOf(id)).articles.firstOrNull { story -> story.id == id } }) {
            if (it == null) error = "This article is no longer available." else model.open(it, fetchedCitation = true)
        }
    }

    fun save(url: String, title: String) {
        request("Saving…", { it.save(SaveLink(url, title.ifBlank { "Untitled" }.take(240))) }) {
            saved = saved + url
            model.refresh()
        }
    }
}

@Composable
internal fun <T> rememberEditorialState(
    model: ReaderViewModel, api: ReaderApi, fetch: (ReaderApi, Boolean) -> T,
): EditorialState<T> {
    val scope = rememberCoroutineScope()
    val state = remember(model, api) { EditorialState(model, api, scope, fetch) }
    LaunchedEffect(state) { state.load() }
    return state
}

@Composable
internal fun <T> EditorialList(
    title: String, state: EditorialState<T>,
    back: () -> Unit = state.model::back,
    scroll: LazyListState = rememberLazyListState(),
    controls: @Composable () -> Unit = {},
    content: LazyListScope.(T) -> Unit,
) {
    Header(title, back) {
        Action("Refresh", enabled = !state.busy) { state.load(refresh = true) }
    }
    controls()
    state.model.notice?.let { Message(it) { state.model.notice = null } }
    state.progress?.let { Message(it) }
    state.error?.let { error ->
        if (state.value == null) {
            Message(error)
            Action("Retry") { state.load() }
        } else Message(error) { state.error = null }
    }
    val page = state.value ?: return
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxWidth().weight(1f), state = scroll, overscrollEffect = null,
            flingBehavior = if (state.model.eInk) NoFling else ScrollableDefaults.flingBehavior(),
        ) { content(page) }
        if (state.model.eInk && (scroll.canScrollBackward || scroll.canScrollForward)) {
            Rule()
            Row(Modifier.fillMaxWidth()) {
                fun turn(direction: Int) {
                    scope.launch { scroll.scrollBy(direction * scroll.layoutInfo.viewportSize.height * .9f) }
                }
                Action("‹  Previous", Modifier.weight(1f), enabled = scroll.canScrollBackward) { turn(-1) }
                Action("Next  ›", Modifier.weight(1f), enabled = scroll.canScrollForward) { turn(1) }
            }
        }
    }
}

@Composable
internal fun EditorialChoices(options: List<Int>, selected: Int, unit: String, select: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth()) {
        options.forEach { value ->
            Action("$value $unit", Modifier.weight(1f), selected = value == selected) { select(value) }
        }
    }
    Rule()
}

@Composable
internal fun EditorialHeadline(text: String, model: ReaderViewModel, lead: Boolean = false) {
    Text(text.ifBlank { "Untitled" }, color = LocalInk.current.body, fontFamily = readingFace(model.library.settings.font),
        fontSize = if (lead) 29.sp else 22.sp, lineHeight = if (lead) 34.sp else 27.sp,
        fontWeight = FontWeight.SemiBold)
}

@Composable
internal fun EditorialNote(text: String) {
    Text(text, color = LocalInk.current.secondary, fontSize = 15.sp, lineHeight = 21.sp)
}

@Composable
internal fun EditorialEmpty(title: String, detail: String, model: ReaderViewModel) {
    Column(Modifier.fillMaxWidth().padding(vertical = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        EditorialHeadline(title, model, lead = true)
        EditorialNote(detail)
    }
}
