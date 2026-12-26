package com.hans.pigeon.reader

import android.content.Context
import android.graphics.Bitmap
import android.view.KeyEvent
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewModelScope
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.util.UUID
import kotlinx.coroutines.cancel
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test

class ReaderUiTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()
    private val name = "reader-ui-${UUID.randomUUID()}"
    private val api = FixtureApi()
    private lateinit var model: ReaderViewModel
    private lateinit var db: ReaderDatabase
    private lateinit var context: Context

    @Before fun start() {
        context = compose.activity.applicationContext
        db = ReaderDatabase(context, name)
        launchReader(restore = false)
    }

    private fun launchReader(restore: Boolean) {
        val accounts = object : ReaderAccounts {
            override fun restore() = if (restore) ReaderSession(db, api) else null
            override fun signIn(password: String): ReaderSession {
                check(password == "local-fixture")
                return ReaderSession(db, api)
            }
            override fun signOut() = Unit
            override fun schedule() = Unit
        }
        compose.runOnUiThread {
            model = ReaderViewModel(accounts, context.getSharedPreferences(name, Context.MODE_PRIVATE))
            compose.activity.setContent { ReaderApp(model, compose.activity.keys) }
        }
    }

    @After fun clear() {
        compose.runOnUiThread { model.viewModelScope.cancel() }
        db.close()
        context.deleteDatabase(name)
        context.deleteSharedPreferences(name)
    }

    private fun await(block: () -> Boolean) = compose.waitUntil(timeoutMillis = 30_000, condition = block)
    private fun visible(text: String) = compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    private fun tap(text: String) = compose.onNodeWithText(text).performClick()
    private fun toolbar(description: String) = compose.onNodeWithContentDescription(description).performClick()
    private fun sidebar(tag: String) {
        compose.onNodeWithTag("Sidebar").performScrollToNode(hasTestTag("Sidebar $tag"))
        compose.onNodeWithTag("Sidebar $tag").assertIsDisplayed().performClick()
    }
    private fun systemBack() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun signIn(withKeyboard: Boolean = false) {
        await { model.ready }
        val field = compose.onNodeWithTag("Password")
        field.performTextInput("local-fixture")
        val button = compose.onNodeWithText("Sign in").assertIsEnabled()
        // The soft keyboard can still be moving the button during a coordinate tap.
        if (withKeyboard) field.performImeAction()
        else button.performSemanticsAction(SemanticsActions.OnClick)
        await { model.library.entries.size == api.articles.size && model.library.lastSync != null && model.progress == null }
        compose.waitForIdle()
        assertEquals(Panel.HOME, model.panel)
        assertNull(compose.activity.keys.turn)
    }

    private fun hardware(key: Int) {
        compose.runOnUiThread {
            assertTrue(compose.activity.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, key)))
            assertTrue(compose.activity.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, key)))
        }
        compose.waitForIdle()
    }

    private fun capture(name: String) {
        if (InstrumentationRegistry.getArguments().getString("screenshots") != "true") return
        val image = compose.onRoot().captureToImage().asAndroidBitmap()
        File(context.cacheDir, "$name.png").outputStream().use {
            image.compress(Bitmap.CompressFormat.PNG, 100, it)
        }
    }

    @Test fun todayUsesLocalMidnightAndForYouKeepsRankAndExplanationsAfterReading() {
        fun readAndSync(story: Story) {
            tap(story.title)
            compose.runOnIdle { assertEquals(story.id, model.current?.story?.id) }
            await { model.current?.article != null || model.current?.problem != null }
            assertNull(model.current?.problem)
            await { compose.activity.keys.turn != null }
            // The fixture returns the original unread ranking on every sync.
            // Check the acknowledged status as well as the optimistic change.
            await { model.library.entries.single { it.story.id == story.id }.story.isRead }
            await { model.library.queued == 0 && model.progress == null }
            assertTrue(api.mutations.any { it.kind == "set_read" && it.value == true && story.id in it.itemIds })
            assertTrue(model.library.entries.single { it.story.id == story.id }.story.isRead)
            tap("‹  Back")
        }
        val start = localTodayStart()
        val first = stories[0].copy(receivedAt = start.toString())
        val yesterday = stories[1].copy(receivedAt = start.minusMillis(1).toString())
        val read = stories[2].copy(receivedAt = start.plusSeconds(1).toString(), isRead = true)
        api.articles = listOf(first, yesterday, read, webSave.copy(receivedAt = start.toString()))
        val reason = "You often read about the coast."
        api.forYouItems = listOf(yesterday.recommendation().copy(explanation = reason), read.recommendation())
        signIn()
        compose.onNodeWithTag("Sidebar For You").assertIsDisplayed()
        tap("Today")
        assertTrue(visible(first.title))
        assertFalse(visible(read.title) || visible(yesterday.title) || visible(webSave.title))
        tap("All")
        assertTrue(visible(read.title))
        tap("Settings")
        tap("‹  Back")
        assertEquals(Destination.Today, model.destination)
        assertEquals(ReadFilter.ALL, model.readFilter)
        compose.onNodeWithTag("Filter Unread").performClick()
        readAndSync(first)
        tap("Show read stories")
        assertTrue(visible(first.title))
        tap("‹  Home")
        tap("For You")
        compose.onNodeWithText(reason).assertIsDisplayed()
        assertFalse(visible(read.title))
        capture("for-you")
        readAndSync(yesterday)
        tap("Show all For You")
        val lead = compose.onNodeWithText(yesterday.title).fetchSemanticsNode().boundsInRoot
        val next = compose.onNodeWithText(read.title).fetchSemanticsNode().boundsInRoot
        assertTrue(lead.top < next.top)
        assertTrue(visible(reason))
    }

    @Test fun forYouFailureOffersTodayAndLeavesTheLibraryAvailable() {
        api.forYouError = ApiError(503)
        signIn()
        tap("For You")
        assertTrue(visible("For You is unavailable right now"))
        tap("Open Today")
        assertEquals(Destination.Today, model.destination)
        tap("‹  Home")
        tap("Unread")
        assertTrue(visible(stories.first().title))
    }

    @Test fun folderFeedAndPickerBackButtonsPreserveTheOrigin() {
        signIn()
        sidebar("folder Science")
        assertTrue(visible(stories[0].title))
        assertFalse(visible(stories[1].title))
        tap("All")
        tap("Feeds")
        assertTrue(visible("All stories in Science"))
        assertFalse(visible("The Coast"))
        tap("Show all feeds")
        assertTrue(visible("Feeds & Folders"))
        tap("‹  Back")
        assertEquals(Destination.Folder("Science"), model.destination)
        assertEquals(ReadFilter.ALL, model.readFilter)
        tap("Feeds")
        tap("The Observatory")
        assertEquals(Destination.Feed(stories.first().feedKey), model.destination)
        tap("‹  Science")
        assertEquals(Destination.Folder("Science"), model.destination)
        tap("‹  Home")
        toolbar("Feeds")
        capture("feeds")
        tap("Essays")
        assertEquals(Destination.Folder("Essays"), model.destination)
        assertTrue(visible(stories[1].title))
        assertFalse(visible(stories[0].title))
        tap("‹  Home")
        toolbar("Feeds")
        tap("‹  Back")
        assertEquals(Panel.HOME, model.panel)
    }

    @Test fun sidebarDisclosureOpensANestedFeedAndRestoresItAfterReading() {
        signIn()
        val list = compose.onNodeWithTag("Sidebar")
        list.performScrollToNode(hasTestTag("Sidebar folder Science"))
        toolbar("Expand Science")
        assertEquals(Panel.HOME, model.panel)
        sidebar("feed ${stories.first().feedKey}")
        assertEquals(Destination.Feed(stories.first().feedKey), model.destination)
        assertNull(compose.activity.keys.turn)
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        compose.onNodeWithTag("Sidebar").assertDoesNotExist()
        systemBack()
        assertEquals(Destination.Feed(stories.first().feedKey), model.destination)
        systemBack()
        systemBack()
        list.performScrollToNode(hasTestTag("Sidebar folder Science"))
        toolbar("Collapse Science")
        compose.onNodeWithTag("Sidebar feed ${stories.first().feedKey}").assertDoesNotExist()
        assertNull(compose.activity.keys.turn)
    }

    @Test fun tabletSidebarCollapsePreservesTheDateFilterAndSelection() {
        signIn()
        val config = compose.activity.resources.configuration
        org.junit.Assume.assumeTrue(sidebarWidth(config.screenWidthDp.toFloat(), config.fontScale) != null)
        compose.onNodeWithText("Choose a story").assertIsDisplayed()
        sidebar("Last 7 Days")
        tap("All")
        toolbar("Collapse sidebar")
        compose.onNodeWithTag("Sidebar").assertDoesNotExist()
        tap("Show sidebar")
        compose.onNodeWithTag("Sidebar").assertIsDisplayed()
        assertEquals(Destination.LastSevenDays, model.destination)
        assertEquals(ReadFilter.ALL, model.readFilter)
        capture("sidebar-week")
    }

    @Test fun editorialViewsRestoreBudgetAndOpenCitationsBeyondTheSnapshot() {
        signIn()
        sidebar("Daily Edition")
        await { visible(stories.first().title) }
        tap("5 min")
        await { api.lastBudget == 5 && visible(stories.first().title) }
        tap(stories.first().title)
        await { model.current?.article != null }
        systemBack()
        await { visible(stories.first().title) }
        assertEquals(5, api.lastBudget)
        systemBack()
        sidebar("Best Links")
        await { visible("A sky chart") }
        tap("What writers said (1)")
        assertNull(db.story(api.citation.id))
        tap("${api.citation.title}  ›")
        await { model.current?.article != null }
        assertTrue(db.story(api.citation.id)?.readable == true)
        systemBack()
        await { visible("Hide citations") }
        systemBack()
        sidebar("Stories")
        await { visible(api.followed.title) }
        assertNull(compose.activity.keys.turn)
    }

    @Test fun smallEInkWindowsKeepViewsAndFolderBrowsingReachableWithLargeText() {
        signIn()
        compose.runOnUiThread {
            compose.activity.setContent {
                val density = Density(LocalDensity.current.density, fontScale = 1.5f)
                CompositionLocalProvider(LocalDensity provides density) {
                    Box(Modifier.size(360.dp, 560.dp)) { ReaderApp(model, compose.activity.keys) }
                }
            }
        }
        capture("compact-home")
        compose.onNodeWithText("For You").assertIsDisplayed()
        sidebar("folder Science")
        assertEquals(Destination.Folder("Science"), model.destination)
        compose.onNodeWithTag("Sidebar").assertDoesNotExist()
        systemBack()
        sidebar("Last 7 Days")
        assertEquals(Destination.LastSevenDays, model.destination)
        assertNull(compose.activity.keys.turn)
    }

    @Test fun scrollModeReturnsToTheSameHomeFolderAndStoryListPosition() {
        api.remote("markRead", JsonPrimitive("manual"))
        api.remote("theme", JsonPrimitive("sepia"))
        api.articles = List(32) { index ->
            stories.first().copy(id = UUID.randomUUID().toString(), title = "Dispatch $index",
                receivedAt = "2026-01-01T00:00:${59 - index}Z", html = "<p>Notes from the field.</p>")
        }
        signIn()
        val extra = List(40) { index ->
            Feed("extra-$index", "Journal $index", true, folders = listOf("Topic ${index + 10}"))
        }
        db.refreshFeeds(model.library.feeds + extra)
        await { model.library.feeds.size == 41 }
        toolbar("Settings")
        tap("Scroll")
        tap("‹  Back")
        capture("scroll-home")
        sidebar("folder Topic 30")
        tap("‹  Home")
        compose.onNodeWithTag("Sidebar folder Topic 30").assertIsDisplayed()
        toolbar("All Stories")
        compose.onNodeWithTag("Story list").performScrollToIndex(18)
        tap("Dispatch 18")
        await { compose.onAllNodesWithTag("Reading surface").fetchSemanticsNodes().isNotEmpty() }
        assertNull(compose.activity.keys.turn)
        tap("‹  Back")
        compose.onNodeWithText("Dispatch 18").assertIsDisplayed()
    }

    @Test fun savedWebArticleShowsItsSiteAndMovesBetweenSavedAndArchive() {
        api.articles = stories + webSave
        signIn()
        tap("Read It Later")
        assertTrue(visible("Saved (1)"))
        assertTrue(visible("Archive (0)"))
        compose.onNodeWithText("1 story  ·  1 offline", substring = true).assertIsDisplayed()
        compose.onNodeWithText("WAYFARER WEEKLY", substring = true).assertIsDisplayed()
        capture("read-it-later")
        api.offline = true
        tap(webSave.title)
        await { compose.activity.keys.turn != null }
        assertTrue(visible("Wayfarer Weekly"))
        tap("Archive")
        await { model.library.entries.single { it.story.saved }.story.isRead }
        tap("‹  Back")
        assertTrue(visible("No saved articles"))
        tap("View archive")
        tap(webSave.title)
        await { compose.activity.keys.turn != null }
        tap("Unarchive")
        await { !model.library.entries.single { it.story.saved }.story.isRead }
        tap("‹  Back")
        assertTrue(visible("No archived saves"))
        tap("View saved")
        assertTrue(visible(webSave.title))
    }

    @Test fun feedPickerCanSearchSavedPublishersAcrossTheWholeLibrary() {
        api.articles = stories + webSave.copy(isRead = true)
        signIn()
        toolbar("Feeds")
        val field = compose.onNodeWithTag("Search titles, authors or sources")
        field.performTextInput("  wayfarer  ")
        field.performImeAction()
        assertEquals(Destination.Search("wayfarer"), model.destination)
        assertTrue(visible(webSave.title))
        assertFalse(visible(stories.first().title))
        tap("Clear")
        assertEquals(Panel.HOME, model.panel)
        toolbar("Feeds")
        field.performTextInput("saved")
        assertTrue(visible("Read It Later"))
        tap("Read It Later")
        tap("Archive (1)")
        assertTrue(visible(webSave.title))
    }

    @Test fun offlinePendingAndFailedSavesExplainWhyTheirOriginalIsNeeded() {
        val pending = webSave.copy(text = null, extractionState = "pending")
        val failed = pending.copy(id = UUID.randomUUID().toString(), title = "Another page", extractionState = "failed")
        api.articles = stories + pending + failed
        signIn()
        api.offline = true
        tap("Read It Later")
        assertTrue(visible("Preparing"))
        assertTrue(visible("Original only"))
        tap(pending.title)
        await { visible("Waiting for the web or iOS reader to extract this link.") }
        tap("Try again")
        await { visible("Waiting for the web or iOS reader to extract this link.") }
        tap("‹  Back")
        tap(failed.title)
        await { visible("Pigeon could not extract this page. Open the original to read it.") }
        assertTrue(visible("Original"))
        tap("‹  Back")
        assertEquals(Destination.ReadItLater, model.destination)
        assertNull(compose.activity.keys.turn)
    }

    @Test fun systemBackUnwindsConfirmationsAndSignOutClearsNavigationAndRankingErrors() {
        api.articles = stories + webSave
        api.forYouError = ApiError(503)
        signIn()
        assertTrue(model.forYouUnavailable)
        tap("Read It Later")
        tap(webSave.title)
        await { compose.activity.keys.turn != null }
        tap("Remove")
        systemBack()
        assertEquals(Panel.STORY, model.panel)
        compose.onNodeWithContentDescription("Reading settings").performClick()
        tap("Sign out")
        systemBack()
        assertEquals(Panel.SETTINGS, model.panel)
        systemBack()
        assertEquals(Panel.STORY, model.panel)
        systemBack()
        assertEquals(Destination.ReadItLater, model.destination)
        assertNull(compose.activity.keys.turn)
        tap("Archive (0)")
        tap("Settings")
        tap("Sign out")
        tap("Sign out")
        await { model.ready && !model.loggedIn }
        assertEquals(Panel.HOME, model.panel)
        assertEquals(Destination.Today, model.destination)
        assertEquals(SavedTab.SAVED, model.savedTab)
        assertEquals(ReadFilter.UNREAD, model.readFilter)
        assertNull(model.parentFolder)
        assertNull(model.feedPickerFolder)
        assertFalse(model.forYouUnavailable)
    }

    @Test fun loginReadTurnSaveAndRestoreOffline() {
        signIn(withKeyboard = true)
        capture("home")
        tap("Unread")
        capture("library")
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        capture("page-one")
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        val second = model.current!!.fraction
        assertTrue(second > 0)
        hardware(KeyEvent.KEYCODE_VOLUME_UP)
        assertEquals(0f, model.current!!.fraction)
        hardware(KeyEvent.KEYCODE_PAGE_DOWN)
        assertEquals(second, model.current!!.fraction)
        hardware(KeyEvent.KEYCODE_PAGE_UP)
        assertEquals(0f, model.current!!.fraction)
        tap("Next  ›")
        assertEquals(second, model.current!!.fraction)
        capture("page-two")
        tap("Mark unread")
        tap("☆ Star")
        tap("Save")
        await { model.library.entries.any { it.saving || it.story.saved } }
        tap("‹  Back")
        await { compose.activity.keys.turn == null }
        await { api.saves.isNotEmpty() && db.queued() == 0 }
        assertFalse(db.story(stories.first().id)!!.isRead)
        assertTrue(db.story(stories.first().id)!!.isStarred)
        assertEquals(second, db.position(stories.first().id))
        tap("‹  Home")
        tap("Read It Later")
        await { visible(stories.first().title) }
        tap("‹  Home")
        toolbar("All Stories")
        api.offline = true
        tap("Sync")
        await { model.status == SyncStatus.OFFLINE }
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        assertEquals(second, model.current!!.fraction)
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        val third = model.current!!.fraction
        assertTrue(third > second)
        await { db.position(stories.first().id) == third }
        tap("‹  Back")
        api.offline = false
        await { model.progress == null }
        tap("Sync")
        await { model.status == SyncStatus.CURRENT && db.queued() == 0 }
        assertEquals(third, api.state[stories.first().positionKey]?.value?.content?.toFloat())
    }

    @Test fun rapidHardwarePressesAdvanceDistinctPagesAndClampAtTheEnds() {
        signIn()
        tap("Unread")
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        hardware(KeyEvent.KEYCODE_VOLUME_UP)
        assertEquals(0f, model.current!!.fraction)
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        val one = model.current!!.fraction
        compose.runOnUiThread {
            repeat(4) {
                val key = KeyEvent.KEYCODE_VOLUME_DOWN
                assertTrue(compose.activity.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, key)))
                assertTrue(compose.activity.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, key)))
            }
        }
        compose.waitForIdle()
        assertEquals((one * 5).coerceAtMost(1f), model.current!!.fraction, .00001f)
        compose.runOnUiThread { repeat(100) { compose.activity.keys.turn!!.invoke(1) } }
        compose.waitForIdle()
        assertEquals(1f, model.current!!.fraction)
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        assertEquals(1f, model.current!!.fraction)
    }

    @Test fun savedConfirmationDoesNotMoveThePageAndSurvivesReopening() {
        signIn()
        tap("Unread")
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        val before = compose.onNodeWithTag("Reading surface").fetchSemanticsNode().boundsInRoot
        tap("Save")
        await { model.library.entries.any { it.story.saved } && db.queued() == 0 }
        val after = compose.onNodeWithTag("Reading surface").fetchSemanticsNode().boundsInRoot
        assertEquals(before, after)
        assertTrue(visible("Saved"))
        tap("‹  Back")
        tap("‹  Home")
        toolbar("All Stories")
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        assertTrue(visible("Saved"))
    }

    @Test fun incomingStatusUpdatesOpenControlsWithoutMovingTheReader() {
        api.remote("markRead", JsonPrimitive("manual"))
        signIn()
        tap("Unread")
        val story = stories.first()
        tap(story.title)
        await { compose.activity.keys.turn != null }
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        val original = model.current!!.fraction
        db.apply(Changes("v1:12", false, listOf(Change("status", story.id, "upsert",
            json.encodeToJsonElement(Status(story.id, true, true)).jsonObject))))
        await { model.library.entries.first().story.isStarred }
        assertTrue(visible("Mark unread"))
        assertTrue(visible("★ Starred"))
        assertEquals(original, model.current!!.fraction)
    }

    @Test fun rapidTypeSizePressesAreAppliedInOrderBeforeTheNextFrame() {
        signIn()
        toolbar("Settings")
        val increase = compose.onNodeWithContentDescription("Increase Text size")
            .fetchSemanticsNode().config[SemanticsActions.OnClick].action!!
        compose.runOnUiThread { repeat(4) { assertTrue(increase()) } }
        await { api.state["fontSize"] != null && db.queued() == 0 }
        assertEquals(22f, db.library().settings.fontSize)
        assertEquals(22f, api.state["fontSize"]!!.value.content.toFloat())
    }

    @Test fun aStoryMarkedReadOnAnotherDeviceCanBeResumedFromHomeAndUnreadWhileOffline() {
        val story = stories.first()
        api.remote(story.positionKey, JsonPrimitive(.41f))
        signIn()
        db.apply(Changes("v1:10", false, listOf(Change("status", story.id, "upsert",
            json.encodeToJsonElement(Status(story.id, true, false)).jsonObject))))
        await { model.library.entries.first().story.isRead }
        api.offline = true
        capture("continue")
        tap("Continue")
        await { compose.activity.keys.turn != null }
        assertEquals(story.id, model.current!!.story.id)
        assertEquals(.41f, model.current!!.fraction)
        assertEquals(0, db.queued())
        tap("‹  Back")
        assertEquals(Panel.HOME, model.panel)
        tap("Unread")
        tap("Continue")
        await { compose.activity.keys.turn != null }
        tap("‹  Back")
        assertEquals(Panel.LIBRARY, model.panel)
        assertEquals(Destination.Unread, model.destination)
    }

    @Test fun aFullyVisibleFeedStoryMeetsTheProgressPolicyWithoutCreatingAPosition() {
        api.remote("markRead", JsonPrimitive("progress"))
        signIn()
        tap("Unread")
        tap(stories[1].title)
        await { compose.activity.keys.turn != null }
        compose.waitForIdle()
        assertTrue(visible("Mark unread"))
        assertEquals(0f, model.current!!.fraction)
        assertEquals(0f, db.position(stories[1].id))
    }

    @Test fun cachedReaderRestartsWithoutANetworkOrAnotherLogin() {
        api.remote("markRead", JsonPrimitive("manual"))
        signIn()
        tap("Unread")
        api.offline = true
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        hardware(KeyEvent.KEYCODE_VOLUME_DOWN)
        val place = model.current!!.fraction
        tap("☆ Star")
        await { db.queued() == 2 }
        compose.runOnUiThread { model.viewModelScope.cancel() }
        db.close()
        db = ReaderDatabase(context, name)
        launchReader(restore = true)
        await { model.status == SyncStatus.OFFLINE && model.library.entries.isNotEmpty() }
        tap("Starred")
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        assertEquals(place, model.current!!.fraction)
        assertTrue(visible("★ Starred"))
        assertTrue(visible("Mark read"))
        assertEquals(2, db.queued())
    }

    @Test fun preferencesReflowDoesNotPublishAndContinuousModeLeavesVolumeAlone() {
        api.remote("markRead", JsonPrimitive("progress"))
        api.remote(stories.first().positionKey, JsonPrimitive(.73f))
        signIn()
        tap("Continue")
        await { compose.activity.keys.turn != null }
        assertEquals(.73f, model.current!!.fraction)
        assertFalse(model.current!!.story.isRead)
        assertEquals(0, db.queued())
        compose.onNodeWithContentDescription("Reading settings").performClick()
        capture("settings")
        compose.onNodeWithContentDescription("Increase Text size").performClick()
        await { model.library.settings.fontSize == 19f }
        tap("Scroll")
        tap("‹  Back")
        await { compose.activity.keys.turn == null && visible("Mark read") &&
            compose.onAllNodesWithTag("Reading surface").fetchSemanticsNodes().isNotEmpty() }
        assertEquals(.73f, model.current!!.fraction)
        assertFalse(model.current!!.story.isRead)
        capture("scroll")
        // A native scrolling child can paint above Compose's header when the
        // reader resumes part-way down a story. The top inset must stay blank.
        val top = compose.onNodeWithText("‹  Back").fetchSemanticsNode().boundsInRoot.top.toInt()
        val bitmap = compose.onRoot().captureToImage().asAndroidBitmap()
        for (y in 0 until top step 2) {
            for (x in 0 until bitmap.width step 4) {
                assertEquals("Article drew outside the scroll viewport", bitmap.getPixel(0, 0), bitmap.getPixel(x, y))
            }
        }
        compose.onNodeWithTag("Reading surface").performTouchInput { swipeUp() }
        await { model.current!!.fraction > .73f && model.current!!.story.isRead }
        tap("Mark unread")
        compose.onNodeWithTag("Reading surface").performTouchInput { swipeUp() }
        assertFalse(model.current!!.story.isRead)
    }
}
