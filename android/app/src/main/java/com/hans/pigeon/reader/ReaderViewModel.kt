package com.hans.pigeon.reader

import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import java.io.IOException
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonPrimitive

internal enum class Panel { HOME, LIBRARY, EDITORIAL, FEEDS, STORY, SETTINGS, SIGN_OUT, REMOVE }

internal data class OpenStory(
    val story: Story,
    val article: ArticleText? = null,
    val fraction: Float = 0f,
    val problem: String? = null,
)

internal class ReaderViewModel(
    private val accounts: ReaderAccounts,
    private val device: SharedPreferences,
) : ViewModel() {
    private val edits = Dispatchers.IO.limitedParallelism(1)
    private var session: ReaderSession? = null
    private var observation: Job? = null
    private var loading: Job? = null
    private var syncJob: Job? = null
    private var delayed: Job? = null
    private var downloadJob: Job? = null
    private var readOverride = false
    private var initialLayoutSeen = false
    private var statusVersion = 0L
    private var lastPosition = 0f
    private var refreshAgain = false
    private var storyReturnPanel = Panel.HOME
    private var settingsReturnPanel = Panel.HOME
    private var feedsReturnPanel = Panel.HOME

    var ready by mutableStateOf(false)
        private set
    var loggedIn by mutableStateOf(false)
        private set
    var signingIn by mutableStateOf(false)
        private set
    var panel by mutableStateOf(Panel.HOME)
        private set
    var library by mutableStateOf(Library())
        private set
    var current by mutableStateOf<OpenStory?>(null)
        private set
    var destination by mutableStateOf<Destination>(Destination.Today)
        private set
    private var selectedFilter by mutableStateOf(ReadFilter.UNREAD)
    val readFilter get() = selectedFilter
    private var selectedTab by mutableStateOf(SavedTab.SAVED)
    val savedTab get() = selectedTab
    var todayStart by mutableStateOf(localTodayStart())
        private set
    var feedPickerFolder by mutableStateOf<String?>(null)
        private set
    var parentFolder by mutableStateOf<String?>(null)
        private set
    var forYouUnavailable by mutableStateOf(false)
        private set
    var search by mutableStateOf("")
    var editorialView by mutableStateOf(EditorialView.EDITION)
        private set
    val editorialApi get() = session?.api
    var sidebarCollapsed by mutableStateOf(false)
        private set
    var libraryPage by mutableIntStateOf(0)
    var eInk by mutableStateOf(device.getBoolean("eInk", true))
        private set
    var progress by mutableStateOf<String?>(null)
        private set
    var downloadProgress by mutableStateOf<String?>(null)
        private set
    var status by mutableStateOf(SyncStatus.CURRENT)
        private set
    var notice by mutableStateOf<String?>(null)

    init {
        viewModelScope.launch {
            try {
                withContext(Dispatchers.IO) { accounts.restore() }?.let { attach(it) }
            } catch (_: Exception) {
                notice = "Sign in again to unlock your library."
            } finally {
                ready = true
            }
        }
    }

    fun signIn(password: String) {
        if (signingIn || password.isEmpty()) return
        signingIn = true
        notice = null
        viewModelScope.launch {
            try {
                val account = withContext(Dispatchers.IO) { accounts.signIn(password) }
                attach(account)
            } catch (e: ApiError) {
                notice = if (e.status == 401) "Check your password and try again." else "Pigeon could not sign you in."
            } catch (_: Exception) {
                notice = "Could not connect securely. Check your connection and try again."
            } finally {
                signingIn = false
            }
        }
    }

    private fun attach(account: ReaderSession) {
        cancelSessionJobs()
        session = account
        loggedIn = true
        resetNavigation()
        current = null
        library = Library()
        status = SyncStatus.CURRENT
        observation = viewModelScope.launch {
            account.db.updates.collectLatest {
                val version = statusVersion
                val snapshot = withContext(edits) { account.db.library() }
                if (account !== session) return@collectLatest
                val changed = library.entries !== snapshot.entries
                library = snapshot
                // A remote read or star can arrive while a page is open. Keep
                // its text and place, and never replace a newer local tap.
                val open = current ?: return@collectLatest
                if (!changed || version != statusVersion) return@collectLatest
                val next = snapshot.entries.firstOrNull { it.story.id == open.story.id }?.story
                    ?: return@collectLatest
                if (open.story.isRead != next.isRead || open.story.isStarred != next.isStarred) {
                    current = open.copy(story = open.story.copy(isRead = next.isRead, isStarred = next.isStarred))
                }
            }
        }
        refresh()
    }

    private fun cancelSessionJobs() {
        observation?.cancel()
        syncJob?.cancel()
        delayed?.cancel()
        downloadJob?.cancel()
        loading?.cancel()
        progress = null
        downloadProgress = null
        refreshAgain = false
    }

    private fun resetNavigation() {
        destination = Destination.Today
        selectedFilter = ReadFilter.UNREAD
        selectedTab = SavedTab.SAVED
        forYouUnavailable = false
        storyReturnPanel = Panel.HOME
        settingsReturnPanel = Panel.HOME
        feedsReturnPanel = Panel.HOME
        editorialView = EditorialView.EDITION
        libraryPage = 0
        openHome()
    }

    fun reconnect() {
        // Keep the old account database, including edits, until reauthentication.
        cancelSessionJobs()
        session = null
        current = null
        loggedIn = false
        library = Library()
        resetNavigation()
    }

    fun signOut() {
        if (panel != Panel.SIGN_OUT) return
        cancelSessionJobs()
        session = null
        ready = false
        current = null
        loggedIn = false
        library = Library()
        resetNavigation()
        viewModelScope.launch {
            try {
                withContext(edits) { accounts.signOut() }
            } catch (_: Exception) {
                notice = "Could not finish clearing this device."
            } finally {
                ready = true
            }
        }
    }

    fun refreshDay() {
        val start = localTodayStart()
        if (start != todayStart) todayStart = start
    }

    fun onForeground() {
        refreshDay()
        if (loggedIn) refresh()
    }

    fun refresh() {
        refreshDay()
        val account = session ?: return
        if (syncJob?.isActive == true) {
            refreshAgain = true
            return
        }
        syncJob = viewModelScope.launch {
            try {
                do {
                    refreshAgain = false
                    val result = withContext(Dispatchers.IO) {
                        account.sync.refresh { message ->
                            viewModelScope.launch { if (session === account) progress = message }
                        }
                    }
                    if (account !== session) return@launch
                    status = result
                    forYouUnavailable = account.sync.forYouUnavailable
                } while (refreshAgain)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (account === session) status = SyncStatus.RETRY
            } finally {
                if (account === session) progress = null
            }
        }
    }

    fun download(entries: List<Entry>) {
        val account = session ?: return
        if (downloadJob?.isActive == true) {
            downloadJob?.cancel()
            return
        }
        val ids = entries.filter { it.needsDownload }.map { it.story.id }
        downloadJob = viewModelScope.launch {
            try {
                withContext(Dispatchers.IO) {
                    account.sync.downloadAll(ids) { message ->
                        viewModelScope.launch { if (session === account) downloadProgress = message }
                    }
                }
                notice = if (ids.isEmpty()) "Available stories are already on this device." else "Download complete."
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                notice = "Download paused. Your downloaded stories are still available."
            } finally {
                if (account === session) downloadProgress = null
            }
        }
    }

    fun collapseSidebar() {
        if (panel == Panel.HOME) openDestination(Destination.Today)
        sidebarCollapsed = true
    }

    fun expandSidebar() {
        sidebarCollapsed = false
    }

    fun editorialLoginRequired() {
        status = SyncStatus.LOGIN
    }

    fun openEditorial(view: EditorialView) {
        leaveStory()
        editorialView = view
        parentFolder = null
        feedPickerFolder = null
        search = ""
        show(Panel.EDITORIAL)
    }

    private fun leaveStory() {
        loading?.cancel()
        current = null
    }

    fun openDestination(
        target: Destination, filter: ReadFilter = ReadFilter.UNREAD, tab: SavedTab = SavedTab.SAVED,
        fromFolder: String? = null,
    ) {
        leaveStory()
        destination = target
        selectedFilter = filter
        selectedTab = tab
        parentFolder = fromFolder
        libraryPage = 0
        feedPickerFolder = null
        search = ""
        panel = Panel.LIBRARY
        notice = null
    }

    fun setReadFilter(filter: ReadFilter) {
        selectedFilter = filter
        libraryPage = 0
    }

    fun setSavedTab(tab: SavedTab) {
        selectedTab = tab
        libraryPage = 0
    }

    fun openFeeds(folder: String? = null) {
        if (panel != Panel.FEEDS) feedsReturnPanel = panel
        feedPickerFolder = folder
        search = ""
        panel = Panel.FEEDS
        notice = null
    }

    fun openHome() {
        leaveStory()
        expandSidebar()
        parentFolder = null
        feedPickerFolder = null
        search = ""
        panel = Panel.HOME
        notice = null
    }

    fun openSearch(query: String) {
        val trimmed = query.trim()
        openDestination(if (trimmed.isEmpty()) Destination.All else Destination.Search(trimmed))
    }

    fun show(destination: Panel) {
        if (destination == Panel.FEEDS) return openFeeds()
        if (destination == Panel.HOME) return openHome()
        if (destination == Panel.SETTINGS && panel != Panel.SETTINGS) settingsReturnPanel = panel
        panel = destination
        notice = null
    }

    fun back() {
        notice = null
        when (panel) {
            Panel.SIGN_OUT -> panel = Panel.SETTINGS
            Panel.REMOVE -> panel = Panel.STORY
            Panel.SETTINGS -> panel = if (current == null) settingsReturnPanel else Panel.STORY
            Panel.FEEDS -> panel = feedsReturnPanel
            Panel.STORY -> {
                leaveStory()
                panel = storyReturnPanel
            }
            Panel.LIBRARY -> {
                val folder = parentFolder
                if (folder != null) openDestination(Destination.Folder(folder)) else openHome()
            }
            Panel.EDITORIAL -> openHome()
            Panel.HOME -> Unit
        }
    }

    fun open(story: Story, fetchedCitation: Boolean = false) {
        val account = session ?: return
        loading?.cancel()
        if (panel != Panel.STORY && panel != Panel.SETTINGS) storyReturnPanel = panel
        show(Panel.STORY)
        readOverride = false
        initialLayoutSeen = false
        current = OpenStory(story)
        loading = viewModelScope.launch {
            try {
                val loaded = withContext(Dispatchers.IO) {
                    if (fetchedCitation) account.db.includeEditorialStory(story)
                    val cached = account.db.story(story.id)
                    // A newer version may have superseded the fetched citation during sync.
                    val emptyCitation = fetchedCitation && !story.readable && cached?.contentVersion == story.contentVersion
                    val full = if (cached?.readable == true || emptyCitation) cached else try {
                        account.sync.download(listOf(story.id))
                        account.db.story(story.id)
                    } catch (e: IOException) {
                        if (cached != null && !cached.canDownload) cached else throw e
                    }
                    val text = full?.articleText()
                    val problem = when {
                        full == null -> "This story is no longer in the library."
                        !text?.text.isNullOrBlank() -> null
                        full.isBodyPruned -> "The full text is no longer stored by Pigeon."
                        full.mediaKind == "video" -> "Open the original to watch this video."
                        full.saved && full.extractionState == "failed" ->
                            "Pigeon could not extract this page. Open the original to read it."
                        full.saved && full.extractionState != "done" -> "Waiting for the web or iOS reader to extract this link."
                        else -> "The feed did not include a readable article."
                    }
                    OpenStory(full ?: story, text, account.db.position(story.id), problem)
                }
                lastPosition = loaded.fraction
                current = loaded
                if (loaded.problem == null && library.settings.markOnOpen(loaded.story)) setRead(true, manual = false)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                current = OpenStory(story, problem = "This story is not downloaded. Reconnect and try again.")
            }
        }
    }

    private fun change(block: (ReaderDatabase) -> Unit) {
        val account = session ?: return
        viewModelScope.launch {
            try {
                withContext(edits) {
                    block(account.db)
                    accounts.schedule()
                }
                if (session !== account) return@launch
                delayed?.cancel()
                delayed = launch {
                    delay(900)
                    refresh()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                if (session === account) notice = "Could not store your change. Check free space and try again."
            }
        }
    }

    fun useEInk(enabled: Boolean) {
        eInk = enabled
        device.edit { putBoolean("eInk", enabled) }
    }

    fun setting(key: String, next: (ReadingSettings) -> JsonPrimitive) {
        change { it.adjustSetting(key, next) }
    }

    fun setRead(value: Boolean, manual: Boolean = true) {
        val open = current ?: return
        statusVersion++
        if (manual) readOverride = true
        current = open.copy(story = open.story.copy(isRead = value))
        change { it.enqueue(open.story.id, "set_read", value) }
    }

    fun firstLayout(id: String, fits: Boolean) {
        val story = current?.story ?: return
        if (initialLayoutSeen || story.id != id) return
        initialLayoutSeen = true
        // Match iOS for fully visible feed stories. A short saved article
        // still requires an explicit archive. Reflow never changes status.
        if (fits && !readOverride && !story.saved && !story.isRead && library.settings.markRead == "progress") {
            setRead(true, manual = false)
        }
    }

    fun toggleStar() {
        val open = current ?: return
        statusVersion++
        val value = !open.story.isStarred
        current = open.copy(story = open.story.copy(isStarred = value))
        change { it.enqueue(open.story.id, "set_starred", value) }
    }

    fun save() {
        val open = current ?: return
        val link = open.story.saveLink()
        if (link == null) {
            notice = "No shareable link or smaller email copy is available."
            return
        }
        notice = null
        change { it.enqueue(open.story.id, "save", link = link) }
    }

    fun remove() {
        val open = current ?: return
        if (panel != Panel.REMOVE || !open.story.saved) return
        change { it.enqueue(open.story.id, "remove_saved") }
        loading?.cancel()
        current = null
        show(storyReturnPanel)
    }

    fun moved(fraction: Float, pageTurn: Boolean) {
        val open = current ?: return
        if (!fraction.isFinite() || panel != Panel.STORY) return
        val depth = fraction.coerceIn(0f, 1f)
        if (depth == lastPosition) return
        if (!pageTurn && depth != 0f && depth != 1f && abs(depth - lastPosition) < .01f) return
        lastPosition = depth
        current = open.copy(fraction = depth)
        change { it.edit(open.story.positionKey, JsonPrimitive(depth)) }
        if (!readOverride && library.settings.markAfterMove(open.story, depth)) setRead(true, manual = false)
    }
}
