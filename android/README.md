# Pigeon for Android

A Kotlin and Jetpack Compose reader for the Pigeon account at
`https://pigeon.hanscho.com`. The app runs on Android 9 or newer. It starts in
e-ink mode, tuned for the Boox Go Color 7 running Android 12.

## Build and sideload

Use a JDK 17 or 21 installation, Android SDK Platform 35, Build Tools 35.0.0
and Android SDK Platform-Tools. Set `JAVA_HOME` and `ANDROID_HOME` to those
installations, and put `$ANDROID_HOME/platform-tools` on your path. From the
repository root run

```sh
cd android
./gradlew :app:assembleDebug
adb devices
adb -s "$BOOX_SERIAL" install -r app/build/outputs/apk/debug/app-debug.apk
```

Before installing, set `BOOX_SERIAL` to the serial shown for the Boox after
enabling USB debugging and authorizing the connection. The APK is
`android/app/build/outputs/apk/debug/app-debug.apk` from the repository root.
Its package ID is `com.hans.pigeon.reader.debug`. The debug key and APK stay
out of Git. The build reuses the open-licensed Geist Serif and Allo fonts
and their licenses from the iOS resources.

Open Pigeon and sign in with the Pigeon password. The app sends it to the
existing HTTPS ClientLogin endpoint. Only the session token is retained,
encrypted with an Android Keystore key. Stories and queued changes live in
app-private SQLite storage, excluded from Android backups. Signing out
removes the current device's cache and unsent changes. Sync before signing
out if you want those changes on your other devices.

## Read

- **Home** opens the library sidebar. On the Boox, choose a view or
  publication to see its stories on the right. Use the sidebar icon to
  widen the list and **Show sidebar** to bring it back. Articles open
  full-width. **Back** restores the list. Narrow windows and larger text
  use one pane at a time. **Continue** reopens an unfinished story.
- **For You** keeps Pigeon’s ranking. **Today** starts at local midnight.
  **Last 7 Days** covers today and the six previous calendar days.
  Switch from **Unread** to **All** to include read stories.
- **Folders** show unread counts. Tap the arrow to show individual
  publications or the name to open the folder. Feeds without a folder
  appear below. The grid button opens **All Stories**. Both **Unread**
  and **All Stories** cover feeds. **Starred** includes saves too.
- **Daily Edition** offers 5, 15 and 30 minute editions. Finishing an
  edition leaves individual read flags alone. Refresh builds a new edition.
- **Best Links** shows links recommended by multiple publications in the
  last 7, 14 or 30 days. Open a link, read the citing articles or save it.
- **Stories** shows followed topics. Open a timeline, include recaps,
  mark it caught up or manage updates. Use **Follow a story** to add one.
  Daily Edition, Best Links and Stories need a connection to load.
- **Read It Later** keeps saved links and articles together. **Saved**
  shows active and queued saves. **Archive** shows read saves. Removing
  a save leaves its source story alone.
- The search button opens **Feeds** to browse folders and publications. Type to
  narrow the list, then choose **Search all stories** to search cached
  titles, authors and sources across feed stories and saved articles.
- **Pages** uses black text on white, static page changes and whole lines.
  While reading, volume down goes forward and volume up goes back. You can
  also swipe horizontally, tap the outer edges or use Previous and Next.
  Page Down and Page Up work too. If the device remaps the side keys,
  assign them to volume for Pigeon.
- **Aa** opens reading settings. **Scroll** returns the volume keys to
  Android and displays the selected theme. Switching modes stays local.
- **Save** adds a Read It Later copy. Stars are independent.

The sidebar requests publication icons from Google’s favicon service using
the domain in the feed metadata. Icon requests use a separate client without
Pigeon credentials. A newspaper icon appears if an icon cannot load.

The article reader renders native text, headings, lists and links. It does not run
page scripts or load remote images, video or tracking pixels. **Original**
opens a source URL externally. Saving a web link keeps the feed copy on
this device while web or iOS extracts the full page. An email without a
source URL can be saved with its body within the Worker's upload limit.

## Offline use and sync

The first sync downloads the library index. Each sync caches the latest
unfinished story, up to 20 unread For You picks, up to 20 unread saved
articles and the 40 newest downloadable feed stories. If For You is
temporarily unavailable, the previous picks stay on this device.
Opening another story fetches its body. **Download**
caches the remaining available stories in the current list. Wait for the
offline count to update before disconnecting. The cache persists across
restarts. A pending link, a video or an article with no stored body may
still require its original source.

Reading, unread reversals, stars, saves and removals use the existing
Worker APIs. Local edits survive restarts. Foreground sync and network-
constrained WorkManager retries send them when the network returns.
**Sync** also checks for changes made on another device.

The optional reader-state endpoint shares the fraction of a story read
and explicit changes to typeface, theme, text size, line spacing, margins,
column width, automatic read policy and reading time labels. Unsupported
fonts fall back locally. E-ink always overrides the palette. A previous
Worker keeps positions and settings local until the endpoint is available.
See the [sync design and rollout notes](https://github.com/hansbbans/pigeon/pull/280).

## Tests

From this directory run

```sh
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebug :app:assembleDebugAndroidTest
```

Use a clean, dedicated test emulator without a real account for the UI and
SQLite tests. For the Boox layout select Android 12 (API 31), portrait,
1264 × 1680 pixels and 300 dpi. With only that emulator attached run

```sh
./gradlew :app:connectedDebugAndroidTest
```

The tests use synthetic stories, a fake account and local HTTP responses.
The JVM tests also read the same API contract fixtures as the Worker and iOS
tests. Those fixtures are excluded from the installable app.
On a physical Boox, check both key directions, text contrast and ghosting.
Then disconnect, turn pages, mark a story unread, save it and restart.
Reconnect and check the result on web and iPhone. A simulator cannot test
the hardware button mapping or the Kaleido panel's refresh behavior.
