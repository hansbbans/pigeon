package com.hans.pigeon.reader

import android.content.Intent
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.displayCutoutPadding
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.core.net.toUri
import androidx.core.view.WindowCompat
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory

class MainActivity : ComponentActivity() {
    internal val keys = PageKeys()
    private val model by viewModels<ReaderViewModel> {
        viewModelFactory {
            initializer {
                ReaderViewModel((application as PigeonApplication).accounts, getSharedPreferences("device", MODE_PRIVATE))
            }
        }
    }
    private val consumedKeys = mutableSetOf<Int>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { ReaderApp(model, keys) }
    }

    override fun onStart() {
        super.onStart()
        model.onForeground()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val turn = keys.turn ?: return super.onKeyDown(keyCode, event)
        val direction = when (keyCode) {
            KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_PAGE_DOWN -> 1
            KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_PAGE_UP -> -1
            else -> return super.onKeyDown(keyCode, event)
        }
        if (event.repeatCount == 0) {
            consumedKeys.add(keyCode)
            turn(direction)
        }
        return true
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean =
        consumedKeys.remove(keyCode) || super.onKeyUp(keyCode, event)
}

@Composable
internal fun ReaderApp(model: ReaderViewModel, keys: PageKeys) {
    val view = LocalView.current
    val context = LocalContext.current
    val palette = Ink.forReader(model.eInk, model.library.settings.theme, isSystemInDarkTheme())
    SideEffect {
        val window = (context as? ComponentActivity)?.window ?: return@SideEffect
        val controller = WindowCompat.getInsetsController(window, view)
        val light = palette.paper.luminance() > .5f
        controller.isAppearanceLightStatusBars = light
        controller.isAppearanceLightNavigationBars = light
    }
    val link: (String) -> Unit = { address ->
        safeLink(address)?.let {
            try {
                context.startActivity(Intent(Intent.ACTION_VIEW, it.toUri()).addCategory(Intent.CATEGORY_BROWSABLE))
            } catch (_: android.content.ActivityNotFoundException) {
                model.notice = "Install a browser to open links."
            }
        }
    }
    BackHandler(enabled = model.loggedIn && model.panel != Panel.HOME) { model.back() }
    // The list leaves composition while a story or settings is open. Keep its
    // position until the reader leaves the view or selects another filter.
    val homeScroll = key(model.loggedIn) { rememberLazyListState() }
    val libraryScroll = key(model.destination, model.readFilter, model.savedTab, model.panel == Panel.HOME) {
        rememberLazyListState()
    }
    MaterialTheme {
        CompositionLocalProvider(LocalInk provides palette) {
            val insets = Modifier.fillMaxSize().background(palette.paper).systemBarsPadding().displayCutoutPadding()
            Box(if (!model.loggedIn || model.panel == Panel.FEEDS) insets.imePadding() else insets) {
                when {
                    !model.ready -> Text("Pigeon", modifier = Modifier.align(Alignment.Center), color = palette.body)
                    !model.loggedIn -> SignIn(model)
                    else -> when (model.panel) {
                        Panel.HOME -> HomePage(model, homeScroll)
                        Panel.LIBRARY -> LibraryPage(model, libraryScroll)
                        Panel.FEEDS -> FeedPicker(model)
                        Panel.STORY -> StoryPage(model, keys, link)
                        Panel.SETTINGS -> SettingsPage(model)
                        Panel.REMOVE -> Confirmation(
                            "Remove this save?",
                            "This removes the Read It Later copy on all your devices. The original story stays in its feed.",
                            "Remove save", model::remove, model::back,
                        )
                        Panel.SIGN_OUT -> Confirmation(
                            "Sign out of Pigeon?",
                            "Downloaded stories on this device will be removed. " +
                                "Any unsent changes will be lost. Your library on the server stays intact.",
                            "Sign out", model::signOut, model::back,
                        )
                    }
                }
            }
        }
    }
}
