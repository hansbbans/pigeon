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
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.displayCutoutPadding
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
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
    MaterialTheme {
        CompositionLocalProvider(LocalInk provides palette) {
            val insets = Modifier.fillMaxSize().background(palette.paper).systemBarsPadding().displayCutoutPadding()
            Box(if (!model.loggedIn || model.panel == Panel.FEEDS) insets.imePadding() else insets) {
                when {
                    !model.ready -> Text("Pigeon", modifier = Modifier.align(Alignment.Center), color = palette.body)
                    !model.loggedIn -> SignIn(model)
                    else -> SignedInReader(model, keys, link)
                }
            }
        }
    }
}

@Composable
private fun SignedInReader(model: ReaderViewModel, keys: PageKeys, link: (String) -> Unit) {
    // Discard saved navigation on sign-out. Keep it across reading, settings and pane changes.
    val saved = rememberSaveableStateHolder()
    val sidebarScroll = rememberLazyListState()
    val libraryScroll = key(model.destination, model.readFilter, model.savedTab, model.panel == Panel.HOME) {
        rememberLazyListState()
    }
    when (model.panel) {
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
        Panel.HOME, Panel.LIBRARY, Panel.EDITORIAL -> BoxWithConstraints(Modifier.fillMaxSize()) {
            val width = sidebarWidth(maxWidth.value, LocalDensity.current.fontScale)
            val split = width != null && !model.sidebarCollapsed
            Row(Modifier.fillMaxSize()) {
                if (split || model.panel == Panel.HOME) {
                    Box(if (width == null) Modifier.fillMaxSize() else Modifier.width(width.dp).fillMaxHeight()) {
                        saved.SaveableStateProvider("sidebar") {
                            HomePage(model, sidebarScroll, if (split) model::collapseSidebar else null)
                        }
                    }
                }
                if (split) Box(Modifier.width(1.dp).fillMaxHeight().background(LocalInk.current.rule))
                if (split || model.panel != Panel.HOME) {
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        if (width != null && model.sidebarCollapsed) {
                            Action("Show sidebar", onClick = model::expandSidebar)
                            Rule()
                        }
                        when (model.panel) {
                            Panel.HOME -> WelcomePane(model)
                            Panel.LIBRARY -> LibraryPage(model, libraryScroll)
                            Panel.EDITORIAL -> key(model.editorialView) {
                                saved.SaveableStateProvider(model.editorialView.name) {
                                    EditorialPage(model.editorialView, model, link)
                                }
                            }
                            else -> Unit
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun WelcomePane(model: ReaderViewModel) {
    val ink = LocalInk.current
    Column(Modifier.fillMaxSize().padding(horizontal = 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        SyncLine(model)
        model.library.resume?.let { ContinueBanner(model, it) }
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                SidebarIcon(SidebarGlyph.NEWSPAPER, ink.secondary, 44.dp)
                Text("Choose a story", Modifier.padding(top = 14.dp), color = ink.body, fontFamily = readingFace(), fontSize = 32.sp,
                    lineHeight = 38.sp, textAlign = TextAlign.Center)
                Text("Select a view or feed in the sidebar.", Modifier.padding(top = 8.dp),
                    color = ink.secondary, fontSize = 16.sp, textAlign = TextAlign.Center)
            }
        }
    }
}

@Composable
internal fun SyncLine(model: ReaderViewModel) {
    val library = model.library
    val lastSync = lastSyncTime(library.lastSync)
    val summary = model.downloadProgress ?: model.progress ?: when {
        library.queued > 0 -> "${library.queued} pending"
        lastSync != null -> "Synced $lastSync"
        else -> "Pigeon"
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Kicker(summary, Modifier.weight(1f))
        Action("Sync", enabled = model.progress == null, onClick = model::refresh)
    }
    Rule()
    SyncMessages(model)
}
