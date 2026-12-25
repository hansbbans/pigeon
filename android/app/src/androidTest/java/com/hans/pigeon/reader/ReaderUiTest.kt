package com.hans.pigeon.reader

import android.content.Context
import android.graphics.Bitmap
import android.view.KeyEvent
import androidx.activity.compose.setContent
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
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
    private fun signIn(withKeyboard: Boolean = false) {
        await { model.ready }
        val field = compose.onNodeWithTag("Password")
        field.performTextInput("local-fixture")
        val button = compose.onNodeWithText("Sign in").assertIsEnabled()
        // The soft keyboard can still be moving the button during a coordinate tap.
        if (withKeyboard) field.performImeAction()
        else button.performSemanticsAction(SemanticsActions.OnClick)
        await { model.library.entries.count { it.offline } == stories.size && model.progress == null }
        compose.waitForIdle()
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

    @Test fun loginReadTurnSaveAndRestoreOffline() {
        signIn(withKeyboard = true)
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
        tap("Saved")
        await { visible(stories.first().title) }
        tap("All")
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
        tap("All")
        tap(stories.first().title)
        await { compose.activity.keys.turn != null }
        assertTrue(visible("Saved"))
    }

    @Test fun incomingStatusUpdatesOpenControlsWithoutMovingTheReader() {
        api.remote("markRead", JsonPrimitive("manual"))
        signIn()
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
        tap("Settings")
        val increase = compose.onNodeWithContentDescription("Increase Text size")
            .fetchSemanticsNode().config[SemanticsActions.OnClick].action!!
        compose.runOnUiThread { repeat(4) { assertTrue(increase()) } }
        await { api.state["fontSize"] != null && db.queued() == 0 }
        assertEquals(22f, db.library().settings.fontSize)
        assertEquals(22f, api.state["fontSize"]!!.value.content.toFloat())
    }

    @Test fun aStoryMarkedReadOnAnotherDeviceCanBeResumedFromUnreadWhileOffline() {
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
    }

    @Test fun aFullyVisibleFeedStoryMeetsTheProgressPolicyWithoutCreatingAPosition() {
        api.remote("markRead", JsonPrimitive("progress"))
        signIn()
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
        tap(stories.first().title)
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
