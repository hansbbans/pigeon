import { createEditorial } from './browser-editorial';
import { createBrowserReaderState } from './browser-reader-state';
import { THEME_STORAGE_KEY, renderBrowserAppClientScript } from './browser-app-client';
import { renderBrowserOfflineScript } from './browser-offline';
import { renderBrowserNotificationsScript } from './browser-notifications';
import { renderBrowserReadingScript } from './browser-reading-preferences';
import { renderBrowserReadabilityScript } from './browser-readability';
import { DEFUDDLE_VERSION } from './browser-defuddle-source';
import { renderBrowserPersonalizationScript } from './browser-personalization';
import { renderBrowserLibraryManagementScript } from './browser-library-management';
import { renderBrowserAppStyles } from './browser-app-styles';
import { renderBrowserTranscriptScript } from './browser-transcript';

export interface BrowserAppShell {
	html: string;
	etag: string;
}

// The shell is a static ~580 KB document per deployment; render it once per
// base URL for the life of the isolate instead of rebuilding it per request.
const browserAppShellCache = new Map<string, BrowserAppShell>();

export function renderBrowserAppShell(baseUrl: string): BrowserAppShell {
	let shell = browserAppShellCache.get(baseUrl);
	if (!shell) {
		const html = buildBrowserAppHtml(baseUrl);
		// Weak on purpose: Cloudflare removes a strong ETag from a Worker response, so the browser
		// would never have one to send back and every load would download the whole shell.
		shell = { html, etag: `W/"${hashBrowserAppHtml(html)}"` };
		browserAppShellCache.set(baseUrl, shell);
	}
	return shell;
}

export function renderBrowserAppHtml(baseUrl: string): string {
	return renderBrowserAppShell(baseUrl).html;
}

function hashBrowserAppHtml(html: string): string {
	// FNV-1a over UTF-16 code units: cheap, deterministic, and only needs to
	// distinguish deployments of the same shell for revalidation.
	let hash = 0x811c9dc5;
	for (let index = 0; index < html.length; index += 1) {
		hash ^= html.charCodeAt(index);
		hash = Math.imul(hash, 0x01000193) >>> 0;
	}
	return `${html.length.toString(16)}-${hash.toString(16).padStart(8, '0')}`;
}

function buildBrowserAppHtml(baseUrl: string): string {
	const config = JSON.stringify({ baseUrl });
	let serverLabel = baseUrl;
	try {
		serverLabel = new URL(baseUrl).host;
	} catch {
		// Keep the configured value visible if it is not a complete URL.
	}
	const inlineScripts = [
		renderBrowserAppClientScript(),
		renderBrowserLibraryManagementScript(),
		renderBrowserReadingScript(),
		renderBrowserReadabilityScript(),
		renderBrowserTranscriptScript(),
		renderBrowserOfflineScript(),
		renderBrowserNotificationsScript(),
		renderBrowserPersonalizationScript(),
	]
		.map((script) => `    <script>${escapeInlineScript(script)}</script>`)
		.join('\n');
	const themeBootstrapScript = renderBrowserAppThemeBootstrapScript();
	const runtimeScript = renderBrowserAppRuntimeScript();

	return `<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <link rel="manifest" href="/app/manifest.webmanifest" />
    <meta name="theme-color" content="#f5f5f6" media="(prefers-color-scheme: light)" />
    <meta name="theme-color" content="#19191b" media="(prefers-color-scheme: dark)" />
    <meta name="apple-mobile-web-app-capable" content="yes" />
    <meta name="apple-mobile-web-app-title" content="Pigeon" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>Pigeon</title>
    <script>${escapeInlineScript(themeBootstrapScript)}</script>
    <style>
${renderBrowserAppStyles()}
    </style>
  </head>
  <body>
    <script>
      window.__PIGEON_CONFIG__ = ${escapeJsonScript(config)};
    </script>
${inlineScripts}
    <div id="app" data-base-url="${escapeHtml(baseUrl)}">
      <section class="login-shell" id="login-screen">
        <div class="login-card">
          <h1>Pigeon</h1>
          <p>Sign in to your reader.</p>
          <form id="login-form">
            <input name="Email" type="text" autocomplete="username" value="pigeon" hidden />
            <label class="login-field" for="password-input">
              <span class="login-field-label">Password</span>
              <input id="password-input" name="Passwd" type="password" autocomplete="current-password" />
            </label>
            <label class="login-remember" for="remember-input">
              <input id="remember-input" name="remember" type="checkbox" value="1" checked />
              <span>Keep me signed in</span>
            </label>
            <button id="login-button" type="submit">Sign in</button>
            <div id="login-error" aria-live="polite"></div>
            <p class="login-help">In Reeder Classic, use the username <strong>pigeon</strong> and this same password.</p>
          </form>
          <div class="login-server">
            <span>Server</span>
            <strong>${escapeHtml(serverLabel)}</strong>
          </div>
          <div class="session-recovery">
            <button class="secondary-button" id="clear-session-button" type="button">Clear saved session</button>
          </div>
        </div>
      </section>

      <section class="reader-shell hidden" id="reader-shell" tabindex="-1">
        <div class="reader-window">
          <div class="reader-grid" id="reader-grid" data-mobile-pane="stream">
            <aside class="panel" id="feeds-panel" aria-label="Feeds">
              <div class="sidebar-top">
                <h1 class="sidebar-brand">Pigeon</h1>
                <button
                  class="icon-button"
                  id="sidebar-unread-filter-button"
                  type="button"
                  data-icon="filter"
                  title="Hide read feeds"
                  aria-label="Hide feeds with no unread articles"
                  aria-pressed="false"
                >Hide read feeds</button>
              </div>
              <div class="sidebar-current">
                <strong id="sidebar-current-title">All items</strong>
                <p id="sidebar-current-meta">Choose a stream to load article previews.</p>
              </div>

              <div class="sidebar-scroll">
                <section class="sidebar-section" id="home-section" aria-label="Home">
                  <div class="list-shell">
                    <ul class="list-reset" id="home-list"></ul>
                  </div>
                </section>

                <section class="sidebar-section" id="real-views-section">
                  <div class="pane-header">
                    <h2>Views</h2>
                  </div>
                  <div class="list-shell">
                    <ul class="list-reset" id="views-list"></ul>
                  </div>
                </section>

                <section class="sidebar-section" id="folder-views-section">
                  <div class="pane-header">
                    <h2>Folders</h2>
                    <p class="status-meta" id="folders-status">Tagged feeds appear here.</p>
                  </div>
                  <div class="list-shell">
                    <ul class="list-reset" id="folders-list"></ul>
                  </div>
                </section>

                <section class="sidebar-section" id="real-feeds-section">
                  <div class="pane-header">
                    <h2>Feeds</h2>
                    <p class="status-meta" id="feeds-status">Uncategorized feeds appear here after login.</p>
                  </div>
                  <div class="list-shell">
                    <ul class="list-reset" id="feeds-list"></ul>
                  </div>
                </section>

                <div class="sidebar-empty hidden" id="sidebar-filter-empty">
                  <p role="status" aria-live="polite">No feeds with unread articles.</p>
                  <button class="sidebar-empty-action" id="sidebar-show-all-button" type="button">Show all feeds</button>
                </div>
              </div>

              <div class="sidebar-footer">
                <button class="icon-button" id="settings-button" type="button" data-icon="gear" title="Settings">Settings</button>
                <button class="icon-button" id="library-button" type="button" data-icon="library" title="Library" aria-controls="library-panel" aria-expanded="false">Library</button>
                <button class="icon-button" id="theme-toggle-button" type="button" data-icon="theme" title="Dark mode" aria-pressed="false">Dark mode: Off</button>
                <button class="icon-button" id="logout-button" type="button" data-icon="logout" title="Sign out">Sign Out</button>
              </div>
            </aside>

            <button
              class="column-resizer"
              id="sidebar-column-resizer"
              type="button"
              aria-label="Resize feeds column"
              aria-controls="feeds-panel"
              aria-orientation="vertical"
              aria-valuemin="224"
              aria-valuemax="520"
              aria-valuenow="224"
              role="separator"
              data-resizer="sidebar"
            ></button>

            <section class="panel" id="articles-panel" aria-label="Articles">
              <div class="stream-header">
                <div class="stream-title-row article-pane-heading">
                  <button class="icon-button" id="stream-back-button" type="button" data-icon="back" title="Feeds">Feeds</button>
                  <button class="icon-button" id="page-sidebar-toggle-button" type="button" data-icon="sidebar" title="Hide sidebar" aria-controls="feeds-panel" aria-expanded="true">Toggle sidebar</button>
                  <div class="sidebar-current">
                    <strong id="articles-heading" tabindex="-1">All items</strong>
                    <p class="status-meta" id="articles-status" role="status" aria-live="polite">Choose a feed to load article previews.</p>
                  </div>
                  <button
                    class="icon-button hidden"
                    id="mark-all-as-read-button"
                    type="button"
                    data-icon="check-all"
                    title="Mark all as read"
                    aria-label="Mark all items in the selected feed or folder as read"
                  >Mark all as read</button>
                  <button class="icon-button" id="search-button" type="button" data-icon="search" title="Search" aria-label="Search" aria-expanded="false" aria-controls="article-query-form">Search</button>
                  <button class="icon-button" id="look-toggle-button" type="button" data-icon="cards" title="Cards look" aria-pressed="false">Cards look</button>
                  <details class="menu" id="article-options-menu">
                    <summary class="icon-button" id="article-options-summary" data-icon="more" title="View options" aria-label="View options">View options</summary>
                    <div class="menu-panel">
                      <label>Show<select id="article-read-filter"><option value="all">All</option><option value="unread">Unread</option><option value="read">Read</option></select></label>
                      <label id="article-kind-field">Type<select id="article-kind-filter"><option value="all">All</option><option value="text">Text</option><option value="video">Video</option></select></label>
                      <label id="article-length-field">Length<select id="article-length-filter"><option value="any">Any length</option><option value="short">Under 5 min</option><option value="medium">5–15 min</option><option value="long">15+ min</option></select></label>
                      <label id="article-sort-field">Sort<select id="article-sort-select"><option value="recommended">Recommended</option><option value="score">Highest score</option><option value="newest">Newest first</option><option value="oldest">Oldest first</option></select></label>
                      <button class="menu-item" id="article-list-mode-button" type="button" aria-pressed="false">Show titles only</button>
                      <button class="menu-item" id="refresh-view-button" type="button">Refresh</button>
                      <hr />
                      <div class="menu-bulk article-bulk-controls">
                        <label>Mark read<select id="article-bulk-select"><option value="above">Above selected</option><option value="below">Below selected</option><option value="age-1">Older than 1 day</option><option value="age-7">Older than 7 days</option><option value="age-30">Older than 30 days</option></select></label>
                        <button class="secondary-button" id="article-bulk-button" type="button">Apply</button>
                      </div>
                    </div>
                  </details>
                </div>
                <div class="article-query-controls" id="article-query-controls">
                  <p id="offline-mode-banner" class="hidden" role="status" aria-live="polite"></p>
                  <form id="article-query-form" class="article-query-search" role="search">
                    <input id="article-search-input" type="search" maxlength="200" aria-label="Search articles" placeholder="Search" />
                    <button class="search-submit" type="submit">Search</button>
                    <button class="icon-button" id="clear-article-search-button" type="button" data-icon="close" title="Clear search">Clear</button>
                  </form>
                  <div class="active-filter-bar hidden" id="article-active-filters" role="status" aria-live="polite">
                    <span id="article-active-filters-label"></span>
                    <button class="text-action-button" id="clear-article-filters-button" type="button">Clear</button>
                  </div>
                  <p id="article-query-status" class="status-meta" role="status" aria-live="polite"></p>
                </div>
                <div class="saved-filters hidden" id="saved-filters" role="group" aria-label="Read It Later filters">
                  <div class="segmented" role="group" aria-label="Show">
                    <button type="button" id="saved-status-unread" aria-pressed="true">Unread</button>
                    <button type="button" id="saved-status-archive" aria-pressed="false">Archive</button>
                  </div>
                  <select id="saved-kind-filter" aria-label="Type"><option value="all">All</option><option value="text">Text</option><option value="video">Video</option></select>
                  <select id="saved-length-filter" aria-label="Length"><option value="any">Any length</option><option value="short">Under 5 min</option><option value="medium">5–15 min</option><option value="long">15+ min</option></select>
                  <select id="saved-sort-select" aria-label="Sort"><option value="newest">Newest saved</option><option value="oldest">Oldest saved</option><option value="shortest">Shortest</option><option value="longest">Longest</option></select>
                </div>
              </div>
              <div id="article-page-controls" class="hidden" role="group" aria-label="Article pages">
                <button id="article-newer-button" type="button" class="secondary-button">Newer</button>
                <button id="article-older-button" type="button" class="secondary-button">Older</button>
              </div>
              <div class="cards-home hidden" id="cards-home" role="region" aria-label="Home"></div>
              <div class="list-shell" id="articles-list-shell">
                <ul class="list-reset" id="articles-list"></ul>
                <button class="secondary-button hidden" id="load-more-button" type="button">Load More</button>
              </div>
              <div class="menu-panel context-menu hidden" id="article-context-menu" role="menu" aria-label="Article list actions">
                <button class="menu-item" id="context-mark-above-button" type="button" role="menuitem" tabindex="-1">Mark above as read</button>
                <button class="menu-item" id="context-mark-below-button" type="button" role="menuitem" tabindex="-1">Mark below as read</button>
              </div>
            </section>

            <button
              class="column-resizer"
              id="stream-column-resizer"
              type="button"
              aria-label="Resize articles column"
              aria-controls="articles-panel"
              aria-orientation="vertical"
              aria-valuemin="288"
              aria-valuemax="640"
              aria-valuenow="340"
              role="separator"
              data-resizer="stream"
            ></button>

            <article class="panel" id="reader-panel" aria-label="Article">
              <div class="reader-pane-surface">
                <div id="notification-action-panel" class="hidden" role="status"><p id="notification-action-text"></p><button id="notification-confirm-button" type="button">Confirm article action</button><button id="notification-cancel-button" type="button">Cancel</button></div>
                <div id="reader-pane-toolbar">
                  <button class="icon-button" id="reader-back-button" type="button" data-icon="back" title="Articles">Articles</button>
                  <button class="icon-button" id="sidebar-toggle-button" type="button" data-icon="sidebar" title="Hide sidebar" aria-controls="feeds-panel" aria-expanded="true">Toggle sidebar</button>
                  <p class="reader-pane-note" id="reader-action-status" role="status" aria-live="polite" aria-atomic="true"></p>
                  <div class="reader-pane-actions" aria-label="Article actions">
                    <button class="icon-button hidden" id="undo-article-button" type="button" data-icon="undo" title="Undo" data-control-tone="subtle" disabled>Undo</button>
                    <button class="icon-button" id="mark-unread-button" type="button" data-icon="check" title="Read (M)" aria-label="Mark selected article as read" aria-keyshortcuts="M" data-control-tone="subtle" disabled>Mark read</button>
                    <button class="icon-button" id="star-article-button" type="button" data-icon="star" title="Star (S)" aria-label="Star selected article" aria-keyshortcuts="S" aria-pressed="false" data-control-tone="subtle" disabled>Star</button>
                    <button class="icon-button hidden" id="copy-link-button" type="button" data-icon="link" title="Copy link">Copy link</button>
                    <button class="icon-button hidden" id="remove-saved-button" type="button" data-icon="trash" title="Remove from Read It Later">Remove from Read It Later</button>
                    <button class="icon-button" id="share-article-button" type="button" data-icon="share" title="Share">Share</button>
                    <button class="icon-button" id="open-original-button" type="button" data-icon="open" title="Open original" data-control-tone="subtle" disabled>Open original</button>
                    <details class="menu" id="article-actions-menu">
                      <summary class="icon-button" data-icon="more" title="More" aria-label="More article actions">More article actions</summary>
                      <div class="menu-panel">
                        <label>View<select id="reader-mode-select"><option value="newsletter">Newsletter</option><option value="reader">Reader</option><option value="website">Website</option></select></label>
                        <hr />
                        <button class="menu-item" id="more-like-button" type="button" disabled>More like this</button>
                        <button class="menu-item" id="not-interested-button" type="button" disabled>Not interested</button>
                        <button class="menu-item" data-preference="less_like_this" type="button" disabled>Less about this topic</button>
                        <button class="menu-item" data-preference="more_analysis" type="button" disabled>More long-form analysis</button>
                        <button class="menu-item" data-preference="hide_story" type="button" disabled>Hide this story</button>
                        <button class="menu-item" data-preference="already_known" type="button" disabled>I already know this</button>
                        <button class="menu-item" data-preference="mute_source" type="button" disabled>Mute source in For You</button>
                      </div>
                    </details>
                  </div>
                </div>
                <div class="reader-scroll" id="reader-scroll">
                  <div class="reader-copy" id="reader-copy">
                    <div class="reader-kicker">
                      <p class="reader-pane-label" id="reader-source-label">Source</p>
                      <p class="reader-pane-note" id="reader-source-note"></p>
                    </div>
                    <strong id="reader-title" tabindex="-1">Select an article</strong>
                    <p class="panel-note" id="reader-meta"></p>
                    <p class="panel-note hidden" id="reader-coverage"></p>
                    <p id="reader-reading-status" role="status" aria-live="polite"></p>
                    <div class="saved-extraction hidden" id="saved-extraction-panel">
                      <p id="saved-extraction-status" role="status" aria-live="polite"></p>
                      <div class="saved-extraction-actions">
                        <button class="secondary-button" id="saved-open-original-button" type="button">Open original</button>
                        <button class="secondary-button" id="saved-retry-button" type="button">Try again</button>
                      </div>
                    </div>
                    <button class="secondary-button" id="load-images-button" type="button" hidden>Load images for this article</button>
                  </div>
                  <section class="reader-player-shell hidden" id="reader-player-shell" aria-label="YouTube video player">
                    <p class="reader-player-label">Video</p>
                    <div class="reader-player-container" id="reader-player-container"></div>
                    <div class="reader-player-bar">
                      <a class="reader-player-fallback" id="reader-player-fallback" href="" target="_blank" rel="noopener">Open in YouTube</a>
                      <button class="transcript-button" id="transcript-button" type="button" data-icon="transcript" hidden>Get transcript</button>
                    </div>
                    <p class="transcript-status" id="transcript-status" role="status" aria-live="polite"></p>
                    <div class="reader-transcript hidden" id="reader-transcript" role="region" aria-label="Transcript" tabindex="0"></div>
                  </section>
                  <div class="reader-frame-shell">
                    <iframe id="reader-frame" title="Article content" sandbox="allow-popups allow-popups-to-escape-sandbox allow-same-origin" srcdoc=""></iframe>
                  </div>
                </div>
              </div>
            </article>
          </div>
        </div>
      </section>

      <aside class="panel sheet hidden" id="settings-panel" aria-label="Settings">
        <header class="sheet-header">
          <h2>Settings</h2>
          <button class="icon-button" id="close-settings-button" type="button" data-icon="close" title="Close">Close</button>
        </header>
        <section class="settings-group reading-preferences">
          <h3>Reading</h3>
          <div class="settings-row">
            <label for="app-theme-select">Appearance</label>
            <select id="app-theme-select"><option value="system">System</option><option value="light">Light</option><option value="dark">Dark</option></select>
          </div>
          <div class="settings-row">
            <label for="look-select">Look</label>
            <select id="look-select"><option value="reeder">Reeder</option><option value="cards">Cards</option></select>
          </div>
          <div class="settings-row">
            <label for="auto-read-select">Mark articles read</label>
            <select id="auto-read-select">
              <option value="manual">Manually</option>
              <option value="opened">When opened</option>
              <option value="progress">After reading 60%</option>
            </select>
          </div>
          <div class="settings-row">
            <label for="show-reading-time">Show reading time</label>
            <input id="show-reading-time" type="checkbox" checked>
          </div>
          <p class="status-meta">M toggles read, S toggles star. An article you mark unread stays unread until you mark it read.</p>
          <p class="status-meta">Your place, article typography, theme and reading preferences sync across Pigeon readers. Image privacy and shortcuts stay on this device.</p>
          <p class="status-meta" id="reading-preference-status" role="status" aria-live="polite"></p>
        </section>
        <details open><summary>Appearance and shortcuts</summary><form id="reading-settings-form">
          <label>Article theme<select id="reading-theme"><option value="app">Match app</option><option value="light">Light</option><option value="dark">Dark</option><option value="sepia">Sepia</option><option value="system">System</option></select></label>
          <label>Typeface<select id="reading-font"><option value="geist">Geist Serif</option><option value="allo">Allo</option><option value="system">System</option><option value="serif">Serif</option><option value="sans">Sans serif</option></select></label>
          <label>Font size<input id="reading-fontSize" type="number" min="14" max="28" step="0.1"></label>
          <label>Line height<input id="reading-lineHeight" type="number" min="1.2" max="2.2" step="0.01"></label>
          <label>Article width<input id="reading-width" type="number" min="480" max="960"></label>
          <label>Margins<input id="reading-margins" type="number" min="0" max="64"></label>
          <label>Density<select id="reading-density"><option value="comfortable">Comfortable</option><option value="compact">Compact</option></select></label>
          <label>Images<select id="reading-imagePolicy"><option value="load">Load directly</option><option value="ask">Ask first</option><option value="proxy">Private proxy</option></select></label>
          <label>Next shortcut<input id="shortcut-next" maxlength="1"></label><label>Previous shortcut<input id="shortcut-previous" maxlength="1"></label><label>Read shortcut<input id="shortcut-read" maxlength="1"></label><label>Star shortcut<input id="shortcut-star" maxlength="1"></label>
          <button type="submit">Save</button><p id="reading-settings-status" role="status"></p>
        </form></details>
        <details><summary>Offline</summary><p>Save articles on this device. Offline search covers saved stories only. Read and star changes wait here until they sync.</p>
        <button id="offline-enable-button" type="button">Save library offline</button><button id="offline-sync-button" type="button">Sync now</button>
        <button id="offline-free-button" type="button">Free read, unstarred bodies older than 30 days</button>
        <label><input id="offline-clear-confirm" type="checkbox">Confirm clearing read, unstarred cached bodies</label><button id="offline-clear-button" type="button">Clear eligible cached bodies</button>
        <p id="offline-status" role="status" aria-live="polite">Offline storage has not been enabled for this account.</p></details>
        <section id="notifications-content" aria-label="Notifications"></section>
        <section id="personalization-content" aria-label="Personalization"></section>
        <section class="settings-group"><h3>Status</h3><div class="status-meta" id="settings-content">Open settings to load status.</div></section>
      </aside>
      <div class="menu-panel context-menu hidden" id="link-context-menu" role="menu" aria-label="Link actions">
        <button class="menu-item" id="link-save-button" type="button" role="menuitem" tabindex="-1">Read It Later</button>
        <button class="menu-item" id="link-open-button" type="button" role="menuitem" tabindex="-1">Open in New Tab</button>
        <button class="menu-item" id="link-copy-button" type="button" role="menuitem" tabindex="-1">Copy Link</button>
      </div>
      <div class="toast hidden" id="app-toast" role="status" aria-live="polite"></div>
      <div id="image-zoom-panel" class="hidden" role="dialog" aria-label="Article image"><button id="close-image-zoom" type="button">Close image</button><img id="zoom-image" alt=""></div>
      <aside class="panel sheet hidden" id="library-panel" aria-label="Library" tabindex="-1">
        <header class="sheet-header"><h2>Library</h2><button class="icon-button" id="close-library-button" type="button" data-icon="close" title="Close">Close</button></header>
        <div id="library-content"></div>
      </aside>
    </div>
    <script>${escapeInlineScript(runtimeScript)}</script>
  </body>
</html>`;
}

export function renderBrowserAppRuntimeScript(): string {
	return `
(() => {
  const config = window.__PIGEON_CONFIG__ || {};
  const client = window.__PIGEON_BROWSER_CLIENT__;
  {
    const standalone = window.matchMedia?.('(display-mode: standalone)')?.matches === true || window.navigator?.standalone === true;
    const rootAddress = window.location?.href ? client.rootAppAddress(window.location.href, standalone) : null;
    if (rootAddress && window.history?.replaceState) window.history.replaceState(window.history.state, '', rootAddress);
    void client.ensureRootServiceWorker(window.navigator?.serviceWorker).catch(() => {});
  }
  const loadDefuddle = client.createScriptLoader(document, ${JSON.stringify('/app/defuddle.js?v=' + DEFUDDLE_VERSION)}, 3000);
  const storageKey = client.AUTH_STORAGE_KEY;
  const themeStorageKey = client.THEME_STORAGE_KEY;
  const columnStorageKey = 'pigeon.browser.column-widths';
  const articleListModeStorageKey = 'pigeon.browser.article-list-mode';
  const autoReadStorageKey = 'pigeon.browser.auto-read';
  const showReadingTimeStorageKey = 'pigeon.browser.show-reading-time';
  const loginScreen = document.getElementById('login-screen');
  const readerShell = document.getElementById('reader-shell');
  const readerGrid = document.getElementById('reader-grid');
  const sidebarColumnResizer = document.getElementById('sidebar-column-resizer');
  const streamColumnResizer = document.getElementById('stream-column-resizer');
  const loginForm = document.getElementById('login-form');
  const loginError = document.getElementById('login-error');
  const passwordInput = document.getElementById('password-input');
  const clearSessionButton = document.getElementById('clear-session-button');
  const rememberInput = document.getElementById('remember-input');
  const logoutButton = document.getElementById('logout-button');
  const themeToggleButton = document.getElementById('theme-toggle-button');
  const articleListModeButton = document.getElementById('article-list-mode-button');
  const settingsButton = document.getElementById('settings-button');
  const settingsPanel = document.getElementById('settings-panel');
  const closeSettingsButton = document.getElementById('close-settings-button');
  const sidebarCurrentTitle = document.getElementById('sidebar-current-title');
  const sidebarCurrentMeta = document.getElementById('sidebar-current-meta');
  const viewsList = document.getElementById('views-list');
  const foldersStatus = document.getElementById('folders-status');
  const foldersList = document.getElementById('folders-list');
  const feedsStatus = document.getElementById('feeds-status');
  const feedsList = document.getElementById('feeds-list');
  const articlesHeading = document.getElementById('articles-heading');
  const articlesStatus = document.getElementById('articles-status');
  const articlesListShell = document.getElementById('articles-list-shell');
  const articleWindowControls = document.getElementById('article-page-controls');
  const articleNewerButton = document.getElementById('article-newer-button');
  const articleOlderButton = document.getElementById('article-older-button');
  const articlesList = document.getElementById('articles-list');
  const loadMoreButton = document.getElementById('load-more-button');
  const markAllAsReadButton = document.getElementById('mark-all-as-read-button');
  const readerSourceLabel = document.getElementById('reader-source-label');
  const readerSourceNote = document.getElementById('reader-source-note');
  const openOriginalButton = document.getElementById('open-original-button');
  const markUnreadButton = document.getElementById('mark-unread-button');
  const starArticleButton = document.getElementById('star-article-button');
  const undoArticleButton = document.getElementById('undo-article-button');
  const autoReadSelect = document.getElementById('auto-read-select');
  const showReadingTimeCheckbox = document.getElementById('show-reading-time');
  const readingPreferenceStatus = document.getElementById('reading-preference-status');
  const searchButton = document.getElementById('search-button');
  const articleQueryControls = document.getElementById('article-query-controls');
  const sidebarToggleButton = document.getElementById('sidebar-toggle-button');
  const streamBackButton = document.getElementById('stream-back-button');
  const readerBackButton = document.getElementById('reader-back-button');
  const readerCopy = document.getElementById('reader-copy');
  const readerScroll = document.getElementById('reader-scroll');
  const popoverMenus = [document.getElementById('article-options-menu'), document.getElementById('article-actions-menu')];
  const lookStorageKey = 'pigeon.browser.look';
  const homeList = document.getElementById('home-list');
  const cardsHome = document.getElementById('cards-home');
  const lookToggleButton = document.getElementById('look-toggle-button');
  const lookSelect = document.getElementById('look-select');
  const pageSidebarToggleButton = document.getElementById('page-sidebar-toggle-button');
  const sidebarCollapsedStorageKey = 'pigeon.browser.sidebar-collapsed';
  const sidebarFilterStorageKey = 'pigeon.browser.sidebar-filter';
  const sidebarUnreadFilterButton = document.getElementById('sidebar-unread-filter-button');
  const sidebarFilterEmpty = document.getElementById('sidebar-filter-empty');
  const sidebarShowAllButton = document.getElementById('sidebar-show-all-button');
  const appThemeSelect = document.getElementById('app-theme-select');
  const articleQueryForm = document.getElementById('article-query-form');
  const articleSearchInput = document.getElementById('article-search-input');
  const clearArticleSearchButton = document.getElementById('clear-article-search-button');
  const articleReadFilterSelect = document.getElementById('article-read-filter');
  const articleOptionsSummary = document.getElementById('article-options-summary');
  const articleKindField = document.getElementById('article-kind-field');
  const articleKindFilterSelect = document.getElementById('article-kind-filter');
  const articleLengthField = document.getElementById('article-length-field');
  const articleLengthFilterSelect = document.getElementById('article-length-filter');
  const articleActiveFiltersBar = document.getElementById('article-active-filters');
  const articleActiveFiltersLabel = document.getElementById('article-active-filters-label');
  const clearArticleFiltersButton = document.getElementById('clear-article-filters-button');
  const articleSortSelect = document.getElementById('article-sort-select');
  const articleSortField = document.getElementById('article-sort-field');
  document.getElementById('refresh-view-button').addEventListener('click',()=>{void sharedReader?.sync();preparedReaderKey='';clearKeptItemIds();renderArticles();void revalidateActiveView({refreshUnread:true});});
  const articleBulkSelect = document.getElementById('article-bulk-select');
  const articleBulkButton = document.getElementById('article-bulk-button');
  const articleContextMenu = document.getElementById('article-context-menu');
  const contextMarkAboveButton = document.getElementById('context-mark-above-button');
  const contextMarkBelowButton = document.getElementById('context-mark-below-button');
  const articleQueryStatus = document.getElementById('article-query-status');
  const libraryButton = document.getElementById('library-button');
  const libraryPanel = document.getElementById('library-panel');
  const closeLibraryButton = document.getElementById('close-library-button');
  const libraryContent = document.getElementById('library-content');
  const readerActionStatus = document.getElementById('reader-action-status');
  const readerTitle = document.getElementById('reader-title');
  const readerCoverage = document.getElementById('reader-coverage');
  const preferenceButtons = Array.from(document.querySelectorAll('[data-preference]'));
  const readerMeta = document.getElementById('reader-meta');
  const readerFrame = document.getElementById('reader-frame');
  const readerPlayerShell = document.getElementById('reader-player-shell');
  const readerPlayerContainer = document.getElementById('reader-player-container');
  const readerPlayerFallback = document.getElementById('reader-player-fallback');
  const transcriptButton = document.getElementById('transcript-button');
  const transcriptStatus = document.getElementById('transcript-status');
  const transcriptPanel = document.getElementById('reader-transcript');
  const settingsContent = document.getElementById('settings-content');
  const DEFAULT_COLUMN_WIDTHS = { sidebar: 224, stream: 340 };
  const COLUMN_WIDTH_LIMITS = {
    sidebar: { minimum: 224, maximum: 520 },
    stream: { minimum: 288, maximum: 640 },
    readerMinimum: 320,
    resizerTotal: 0,
  };
  let session = client.createLoggedOutSession();
  let activeValidationId = 0;
  let activeLoginAttemptId = 0;
  let activeViewRequestId = 0;
  let activeStatusRequestId = 0;
  let activeContentRequestId = 0;
  let views = [];
  let subscriptions = [];
  let unreadCountRequestId = 0;
  // Today's and Last 7 Days' unread counts, each from its own request (see refreshWindowUnreadCount).
  const windowUnreadCounts = { today: { stored: null, inFlight: null, stale: false }, 'last-7-days': { stored: null, inFlight: null, stale: false } };
  // For You's sidebar number, as on iOS: the unread stories of its ranked pool.
  // The pool comes from For You's own list, or, so the number shows without
  // opening it, from one body-less request a few seconds after the first list
  // loads. Read state then follows local changes and list refreshes; the pool
  // is fetched again when For You opens, when its topics change, or when the
  // tab comes back after FOR_YOU_POOL_MAX_AGE_MS (each fetch ranks the pool on
  // the recommendations Worker, so never per sidebar refresh).
  const FOR_YOU_POOL_DELAY_MS = 3000;
  const FOR_YOU_POOL_MAX_AGE_MS = 15 * 60 * 1000;
  const FOR_YOU_POOL_RETRY_MS = 60 * 1000;
  let forYouPool = null; // { read: Map<reader id, boolean>, generation, token, sequence, fetchedAt }
  let forYouPoolTimer = null;
  let forYouPoolRequest = null;
  let forYouPoolRetryAt = 0;
  let forYouPoolSequence = 0;
  let forYouPoolStaleThrough = 0; // loads up to this sequence answer from before a mute or topic change
  // Pool loads still out, and this page's read changes to pool stories (or to
  // any story while a load is out), so an answer that left before a change
  // cannot undo it, cached or not. Pruned to the pool when no load is out.
  const forYouPoolLoads = new Set();
  const forYouReadVersions = new Map(); // reader id -> { version, read }
  let inFlightUnreadCountRequest = null;
  let activeItemIdsPageRequest = null;
  let activeViewId = 'all';
  // The look: 'reeder' (sidebar, list and reader side by side) or 'cards' (the
  // sidebar and one page: the cards of a list, or the open story over them).
  let look = 'reeder';
  // Sidebar filter: 'all' shows every folder/feed, 'unread' hides those with 0 unread articles.
  let sidebarFilter = 'all';
  // Cards only: Home, the tile page, shows in place of the list. It is not a view.
  let cardsHomeShown = false;
  // Cards: the list and scroll position the cards had when a story opened over them.
  let cardsScrollMemory = null;
  let folderColorCache = { views: null, indices: new Map() };
  // Cards: the story the reader opened in this visit to the list (a click, j/k,
  // a notification). Only it is drawn as chosen; the story picked when the list
  // arrives is not. Reeder draws its selection as before.
  let cardsOpenedStory = null;
  // Each loaded story's first picture, found once per story object (the Front
  // Page asks on every render and every j/k step).
  const heroImageUrls = new WeakMap();
  // Each Front Page picture's natural size once it has loaded ('failed' when it
  // could not), by its own address, so a logo or banner is left out from then on
  // and never chosen as a lead.
  const previewImageSizes = new Map();
  let frontPageRelayoutQueued = false;
  // The leads drawn whenever a story is opened on a Front Page: while the reader
  // stays in that list its pages keep them, so pictures arriving later never
  // reorder the stories under j/k.
  let frontPagePins = null;
  // A feed's kicker colour never changes, so each stream id is hashed once.
  const kickerColorIndices = new Map();
  // Home's tiles as last drawn: they are rebuilt only when this changes.
  let cardsHomeSignature = null;
  let pendingNotificationAction=null;
  let offlineLibrary=null; let offlineOpening=null; let offlineSession=false; let offlineBusy=false; let offlineQueuedCount=0; let notificationPanel=null;
  const offlineStatus=document.getElementById('offline-status');
  const offlineEnableButton=document.getElementById('offline-enable-button'); const offlineSyncButton=document.getElementById('offline-sync-button');
  const readingTools = window.PigeonReading;
  let readingPreferences = readingTools ? readingTools.readPreferences(window.localStorage) : null;
  // The header column follows the same width and margins as the article frame, so the
  // title and the body text start on the same edge whatever the saved preference.
  function applyReaderMeasure() {
    if(!readingPreferences) return;
    readerScroll.style.setProperty('--reader-measure', readingPreferences.width+'px');
    readerScroll.style.setProperty('--reader-gutter', readingPreferences.margins+'px');
    if(typeof readingTools.fontStack==='function') document.documentElement.style.setProperty('--reading-font', readingTools.fontStack(readingPreferences));
  }
  applyReaderMeasure();
  let readingRenderRequest = 0; let preparedReaderKey = ''; let readingAccountHash = ''; let readingData = {modes:{},positions:{}};
  let readingIdentityPromise = null; let positionSaveTimer = null; let consentItemId = null;
  let sharedReader = null, readerSyncTimer = null, localReadingSettings = null;
  const extractedArticles = new Map(); const previewImages = new Map(); const readingObjectURLs = new Set();
  let frameObjectURLs=new Set();let visiblePreviewSources=new Set();
  const readerModeSelect = document.getElementById('reader-mode-select'); const readingStatus = document.getElementById('reader-reading-status');
  const loadImagesButton = document.getElementById('load-images-button'); const zoomPanel = document.getElementById('image-zoom-panel');
  const articlesPanel = document.getElementById('articles-panel'); const readerPanel = document.getElementById('reader-panel');
  const zoomImage = document.getElementById('zoom-image');
  // Read It Later.
  const savedFiltersStorageKey = 'pigeon.browser.saved-filters';
  const savedAttemptsStorageKey = 'pigeon.browser.saved-extraction-attempts';
  const MAX_SAVED_EXTRACTION_ATTEMPTS = 3;
  const savedFiltersBar = document.getElementById('saved-filters');
  const savedStatusUnreadButton = document.getElementById('saved-status-unread');
  const savedStatusArchiveButton = document.getElementById('saved-status-archive');
  const savedKindFilter = document.getElementById('saved-kind-filter');
  const savedLengthFilter = document.getElementById('saved-length-filter');
  const savedSortSelect = document.getElementById('saved-sort-select');
  const copyLinkButton = document.getElementById('copy-link-button');
  const removeSavedButton = document.getElementById('remove-saved-button');
  const savedExtractionPanel = document.getElementById('saved-extraction-panel');
  const savedExtractionStatus = document.getElementById('saved-extraction-status');
  const savedRetryButton = document.getElementById('saved-retry-button');
  const savedOpenOriginalButton = document.getElementById('saved-open-original-button');
  const linkContextMenu = document.getElementById('link-context-menu');
  const linkSaveButton = document.getElementById('link-save-button');
  const linkOpenButton = document.getElementById('link-open-button');
  const linkCopyButton = document.getElementById('link-copy-button');
  const appToast = document.getElementById('app-toast');
  let savedFilters = client.normalizeSavedFilters(null);
  let linkContextTarget = null;
  let toastTimer = null;
  // One request per URL at a time, so rapid repeated saves cannot race.
  const inFlightSaves = new Map();
  const savedExtractionJobs = new Map();
  const savedExtractionErrors = new Map();
  let pendingSavedRemoval = null;
  let recommendationSort = 'recommended';
  let recommendationEpoch = 0;
  let recommendationExclusions = new Set();
  let recommendationDetails = new Map();
  let personalizationService = null;
  let personalizationPanel = null;
  let pendingFeedback = null;
  const personalizationContent = document.getElementById('personalization-content');
  const moreLikeButton = document.getElementById('more-like-button');
  const notInterestedButton = document.getElementById('not-interested-button');
  let itemIds = [];
  let nextItemIdsContinuation = '';
  let isLoadingItemIdsPage = false;
  let loadedItemsById = {};
  let inFlightContentIds = [];
  let selectedItemId = null;
  // In a folder a story can be drawn twice; this is the copy the reader chose
  // ({ itemId, key }, key a folder section key). It applies only while that
  // story is selected; otherwise the story's first copy is the selected one.
  let selectedCopy = null;
  // Which list and window the article rows on screen were drawn for, so a
  // folder's scroll anchor only carries over a redraw of the same rows.
  let renderedArticleListIdentity = null;
  let articleContextTarget = null;
  let pendingArticleMutation = null;
  let readerActionTarget = '';
  let readerActionSelectionId = 0;
  let readerActionMessage = '';
  let articleStateMutationId = 0;
  const articleStateMutations = new Map();
  let undoArticleMutation = null;
  let heldReaderArticle = null;
  // Snapshot list: rows of the open view that left its read filter stay until a deliberate refresh.
  let keptItemIds = { queryKey: '', ids: new Set() };
  let autoReadPolicy = 'opened';
  let showReadingTime = true;
  // Items whose reader-mode word count was already reported this session.
  const reportedWordCounts = new Set();
  let autoReadAttempt = '';
  let queuedAutoRead = null;
  let readyReaderItemId = null;
  const manuallyUnreadItemIds = new Set();
  // Stories passed over and not yet marked, each with the item as it was when
  // left: switching view clears loadedItemsById before the write can go out.
  const passedOverStories = new Map();
  // Stories the reader moved to (j, k, a click, a window step), not the list's
  // own pick. Their automatic When opened read is tagged so the ranker can tell
  // a headline passed over from a bulk or manual mark. Entries go once sent.
  const readerOpenedItemIds = new Set();
  // The story whose body the reader last showed on screen: only a story shown
  // counts as opened when the reader moves past it.
  let shownReaderItemId = null;
  let articleSearchQuery = '';
  let articleReadFilter = 'all';
  let articleKindFilter = 'all';
  let articleLengthFilter = 'any';
  const MAX_LENGTH_FILTER_AUTO_PAGES = 3;
  let articleSortOrder = 'newest';
  // Folder sections a reader opened with "N more", per folder for the page session.
  const expandedFolderSections = new Map();
  // Last 7 Days' window, fixed when a load of the view starts so a response
  // landing after midnight still matches its list; a revalidation after midnight
  // reloads it. (Today's search keeps a live window: its key rolls at midnight.)
  const viewDayBounds = new Map();
  // Read rows render compact, except rows a list has already shown in full this
  // page session: those stay full, only dimmed. So a loaded row never changes
  // height in a list, and a list's saved scrollTop stays valid when the reader
  // comes back to it. Keyed by list (view and query); a reload starts over.
  const fullRowIdsByList = new Map();
  let membershipRootRequestId = 0;
  let activeLoadedQueryKey = '';
  let queuedQueryReload = null;
  let libraryController = null;
  let libraryPanelRequestId = 0;
  let statusLoaded = false;
  let activeFrameDocument = null;
  let theme = client.normalizeBrowserTheme(null);
  let articleListMode = 'preview';
  let expandedFolderIds = new Set();
  let activeColumnResize = null;
  let appliedColumnWidths = { ...DEFAULT_COLUMN_WIDTHS };
  let activeYouTubeVideoId = null;
  let keyboardRevealSelection = null;
  const ARTICLE_WINDOW_SIZE = 200;
  const MAX_CACHED_ARTICLES = 500;
  const MAX_CACHED_ARTICLE_METADATA = 2000;
  const CONTENT_REQUEST_CONCURRENCY = 2;
  let accountGeneration = 0;
  let articleCache = new Map();
  let articleMetadataCache = new Map();
  let viewStates = new Map();
  let inFlightMembershipRequests = new Map();
  let inFlightNavigationRequest = null;
  let inFlightContentRequests = new Map();
  let activeContentRequestCount = 0;
  let contentRequestQueue = [];
  let activeContentRequestJobs = new Set();
  let renderedReaderItemId = null;
  // The article whose saved reading position has been applied to the frame. Separate from
  // renderedReaderItemId because the loading placeholder also renders under the article's id.
  let readerPositionAppliedFor = null;
  let readerFrameScrollTop = 0;
  let pendingReaderFrameScrollTop = null;

  const accountStorageKey = storageKey + '.account';

  function getStoredToken() {
    return window.sessionStorage.getItem(storageKey);
  }

  function getStoredAccountHash() {
    return window.sessionStorage.getItem(accountStorageKey);
  }

  function setStoredToken(token, accountHash) {
    window.sessionStorage.setItem(storageKey, token);
    if (accountHash) window.sessionStorage.setItem(accountStorageKey, accountHash);
    else window.sessionStorage.removeItem(accountStorageKey);
  }

  function clearStoredToken() {
    window.sessionStorage.removeItem(storageKey);
    window.sessionStorage.removeItem(accountStorageKey);
  }

  function getSystemTheme() {
    return typeof window.matchMedia === 'function' && window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
  }

  function hasStoredTheme() {
    try {
      return window.localStorage.getItem(themeStorageKey) !== null;
    } catch (_error) {
      return false;
    }
  }

  function getStoredTheme() {
    try {
      const storedTheme = window.localStorage.getItem(themeStorageKey);
      return storedTheme === null ? getSystemTheme() : client.normalizeBrowserTheme(storedTheme);
    } catch (_error) {
      return getSystemTheme();
    }
  }

  function setStoredTheme(nextTheme) {
    try {
      window.localStorage.setItem(themeStorageKey, nextTheme);
    } catch (_error) {
      // Ignore storage failures and keep the in-memory theme.
    }
  }

  function normalizeArticleListMode(value) {
    return value === 'titles' ? 'titles' : 'preview';
  }

  function getStoredArticleListMode() {
    try {
      return normalizeArticleListMode(window.localStorage.getItem(articleListModeStorageKey));
    } catch (_error) {
      return 'preview';
    }
  }

  function setStoredArticleListMode(nextMode) {
    try {
      window.localStorage.setItem(articleListModeStorageKey, normalizeArticleListMode(nextMode));
    } catch (_error) {
      // Ignore storage failures and keep the in-memory article list mode.
    }
  }

  function clampNumber(value, minimum, maximum) {
    return Math.min(Math.max(value, minimum), maximum);
  }

  function getColumnWidthPropertyName(column) {
    return column === 'sidebar' ? '--sidebar-column-width' : '--stream-column-width';
  }

  function getStoredColumnWidths() {
    try {
      const parsed = JSON.parse(window.localStorage.getItem(columnStorageKey) || '{}');
      return {
        sidebar: Number.isFinite(parsed.sidebar) ? parsed.sidebar : null,
        stream: Number.isFinite(parsed.stream) ? parsed.stream : null,
      };
    } catch (_error) {
      return { sidebar: null, stream: null };
    }
  }

  function setStoredColumnWidths(widths) {
    try {
      window.localStorage.setItem(columnStorageKey, JSON.stringify(widths));
    } catch (_error) {
      // Ignore storage failures and keep the visible layout.
    }
  }

  function getReaderGridWidth() {
    if (!readerGrid || typeof readerGrid.getBoundingClientRect !== 'function') {
      return 0;
    }

    return readerGrid.getBoundingClientRect().width || 0;
  }

  function getColumnWidthBudget() {
    const gridWidth = getReaderGridWidth();
    if (!gridWidth) {
      return null;
    }

    const hiddenSidebarWidth = readerGrid.classList.contains('is-sidebar-collapsed')
      ? (appliedColumnWidths.sidebar ?? DEFAULT_COLUMN_WIDTHS.sidebar)
      : 0;
    return gridWidth - COLUMN_WIDTH_LIMITS.readerMinimum - COLUMN_WIDTH_LIMITS.resizerTotal + hiddenSidebarWidth;
  }

  function getCurrentColumnWidths() {
    const storedWidths = getStoredColumnWidths();
    const sidebarWidth = storedWidths.sidebar ?? DEFAULT_COLUMN_WIDTHS.sidebar;
    const streamWidth = storedWidths.stream ?? DEFAULT_COLUMN_WIDTHS.stream;
    return { sidebar: sidebarWidth, stream: streamWidth };
  }

  function getAppliedColumnWidth(column) {
    if (!readerGrid || !readerGrid.style || typeof readerGrid.style.getPropertyValue !== 'function') {
      return null;
    }

    const value = Number.parseFloat(readerGrid.style.getPropertyValue(getColumnWidthPropertyName(column)));
    return Number.isFinite(value) ? value : null;
  }

  function getVisibleColumnWidths() {
    return {
      sidebar: getAppliedColumnWidth('sidebar') ?? appliedColumnWidths.sidebar,
      stream: getAppliedColumnWidth('stream') ?? appliedColumnWidths.stream,
    };
  }

  function canApplyColumnWidths() {
    return isReaderVisible() && Boolean(getReaderGridWidth());
  }

  function normalizeColumnWidths(widths, preferredColumn) {
    const sidebarMinimum = COLUMN_WIDTH_LIMITS.sidebar.minimum;
    const streamMinimum = COLUMN_WIDTH_LIMITS.stream.minimum;
    const sidebarMaximum = COLUMN_WIDTH_LIMITS.sidebar.maximum;
    const streamMaximum = COLUMN_WIDTH_LIMITS.stream.maximum;
    const widthBudget = getColumnWidthBudget() ?? sidebarMaximum + streamMaximum;

    let sidebarWidth = clampNumber(
      widths.sidebar ?? DEFAULT_COLUMN_WIDTHS.sidebar,
      sidebarMinimum,
      Math.max(sidebarMinimum, Math.min(sidebarMaximum, widthBudget - streamMinimum)),
    );
    let streamWidth = clampNumber(
      widths.stream ?? DEFAULT_COLUMN_WIDTHS.stream,
      streamMinimum,
      Math.max(streamMinimum, Math.min(streamMaximum, widthBudget - sidebarMinimum)),
    );

    const overflow = sidebarWidth + streamWidth - widthBudget;
    if (overflow > 0) {
      if (preferredColumn === 'sidebar') {
        streamWidth = clampNumber(
          streamWidth - overflow,
          streamMinimum,
          Math.max(streamMinimum, Math.min(streamMaximum, widthBudget - sidebarWidth)),
        );
      } else {
        sidebarWidth = clampNumber(
          sidebarWidth - overflow,
          sidebarMinimum,
          Math.max(sidebarMinimum, Math.min(sidebarMaximum, widthBudget - streamWidth)),
        );
      }
    }

    return { sidebar: sidebarWidth, stream: streamWidth };
  }

  function getColumnValueBounds(column) {
    const widthBudget = getColumnWidthBudget();
    if (!widthBudget) {
      return column === 'sidebar'
        ? { minimum: COLUMN_WIDTH_LIMITS.sidebar.minimum, maximum: COLUMN_WIDTH_LIMITS.sidebar.maximum }
        : { minimum: COLUMN_WIDTH_LIMITS.stream.minimum, maximum: COLUMN_WIDTH_LIMITS.stream.maximum };
    }

    if (column === 'sidebar') {
      return {
        minimum: COLUMN_WIDTH_LIMITS.sidebar.minimum,
        maximum: Math.max(
          COLUMN_WIDTH_LIMITS.sidebar.minimum,
          Math.min(COLUMN_WIDTH_LIMITS.sidebar.maximum, widthBudget - COLUMN_WIDTH_LIMITS.stream.minimum),
        ),
      };
    }

    return {
      minimum: COLUMN_WIDTH_LIMITS.stream.minimum,
      maximum: Math.max(
        COLUMN_WIDTH_LIMITS.stream.minimum,
        Math.min(COLUMN_WIDTH_LIMITS.stream.maximum, widthBudget - COLUMN_WIDTH_LIMITS.sidebar.minimum),
      ),
    };
  }

  function updateColumnResizerState(widths) {
    const nextWidths = widths || getVisibleColumnWidths();
    const controls = [
      { column: 'sidebar', handle: sidebarColumnResizer },
      { column: 'stream', handle: streamColumnResizer },
    ];

    for (const control of controls) {
      if (!control.handle || typeof control.handle.setAttribute !== 'function') {
        continue;
      }

      const bounds = getColumnValueBounds(control.column);
      const width = Math.round(nextWidths[control.column]);
      control.handle.setAttribute('aria-valuemin', String(Math.round(bounds.minimum)));
      control.handle.setAttribute('aria-valuemax', String(Math.round(bounds.maximum)));
      control.handle.setAttribute('aria-valuenow', String(width));
      control.handle.setAttribute('aria-valuetext', width + ' pixels');
    }
  }

  function applyColumnWidth(column, width) {
    if (!readerGrid || !readerGrid.style || !Number.isFinite(width)) {
      return;
    }

    readerGrid.style.setProperty(getColumnWidthPropertyName(column), Math.round(width) + 'px');
  }

  function applyColumnWidths(widths, preferredColumn) {
    if (!canApplyColumnWidths()) {
      updateColumnResizerState(widths);
      return null;
    }

    const normalizedWidths = normalizeColumnWidths(widths, preferredColumn);
    applyColumnWidth('sidebar', normalizedWidths.sidebar);
    applyColumnWidth('stream', normalizedWidths.stream);
    appliedColumnWidths = normalizedWidths;
    updateColumnResizerState(normalizedWidths);
    return normalizedWidths;
  }

  function applyStoredColumnWidths() {
    return applyColumnWidths(getCurrentColumnWidths());
  }

  function persistColumnWidths(widths) {
    if (!widths) {
      return;
    }

    setStoredColumnWidths({
      sidebar: Math.round(widths.sidebar),
      stream: Math.round(widths.stream),
    });
  }

  function beginColumnResize(column, event) {
    if (!readerGrid || typeof event.clientX !== 'number' || !canApplyColumnWidths()) {
      return;
    }

    const target = event.currentTarget || event.target;
    const currentWidths = getVisibleColumnWidths();
    const startWidth = currentWidths[column];
    activeColumnResize = {
      column,
      startX: event.clientX,
      startWidth,
      widths: currentWidths,
      handle: target && typeof target.classList !== 'undefined' ? target : null,
    };

    if (activeColumnResize.handle) {
      activeColumnResize.handle.classList.add('is-dragging');
      if (typeof activeColumnResize.handle.setPointerCapture === 'function' && typeof event.pointerId === 'number') {
        activeColumnResize.handle.setPointerCapture(event.pointerId);
      }
    }

    if (typeof event.preventDefault === 'function') {
      event.preventDefault();
    }
  }

  function updateColumnResize(event) {
    if (!activeColumnResize || typeof event.clientX !== 'number') {
      return;
    }

    const nextWidth = activeColumnResize.startWidth + event.clientX - activeColumnResize.startX;
    activeColumnResize.widths = applyColumnWidths(
      {
        ...activeColumnResize.widths,
        [activeColumnResize.column]: nextWidth,
      },
      activeColumnResize.column,
    );

    if (typeof event.preventDefault === 'function') {
      event.preventDefault();
    }
  }

  function endColumnResize() {
    if (!activeColumnResize) {
      return;
    }

    if (activeColumnResize.handle) {
      activeColumnResize.handle.classList.remove('is-dragging');
    }
    persistColumnWidths(activeColumnResize.widths);
    activeColumnResize = null;
  }

  function resizeColumnFromKeyboard(column, event) {
    if (!canApplyColumnWidths()) {
      return;
    }

    const key = event && typeof event.key === 'string' ? event.key : '';
    const direction = key === 'ArrowRight' ? 1 : key === 'ArrowLeft' ? -1 : 0;
    const currentWidths = getVisibleColumnWidths();
    const bounds = getColumnValueBounds(column);
    const step = event && event.shiftKey ? 48 : 16;
    let nextWidth = currentWidths[column];

    if (direction) {
      nextWidth += direction * step;
    } else if (key === 'Home') {
      nextWidth = bounds.minimum;
    } else if (key === 'End') {
      nextWidth = bounds.maximum;
    } else {
      return;
    }

    const nextWidths = applyColumnWidths(
      {
        ...currentWidths,
        [column]: nextWidth,
      },
      column,
    );
    persistColumnWidths(nextWidths);

    if (typeof event.preventDefault === 'function') {
      event.preventDefault();
    }
  }

  function wireColumnResizer(handle, column) {
    if (!handle) {
      return;
    }

    handle.addEventListener('pointerdown', (event) => {
      beginColumnResize(column, event);
    });
    handle.addEventListener('keydown', (event) => {
      resizeColumnFromKeyboard(column, event);
    });
  }

  function renderThemeToggle() {
    themeToggleButton.textContent = theme === 'dark' ? 'Dark mode: On' : 'Dark mode: Off';
    themeToggleButton.setAttribute('aria-pressed', theme === 'dark' ? 'true' : 'false');
    appThemeSelect.value = hasStoredTheme() ? theme : 'system';
  }

  function clearStoredTheme() {
    try {
      window.localStorage.removeItem(themeStorageKey);
    } catch (_error) {
      // Storage may be unavailable; the in-memory theme still applies.
    }
  }

  function renderArticleListModeToggle() {
    articleListModeButton.textContent = 'Show titles only';
    articleListModeButton.setAttribute('aria-pressed', articleListMode === 'titles' ? 'true' : 'false');
  }

  function applyTheme(nextTheme) {
    theme = client.normalizeBrowserTheme(nextTheme);
    document.documentElement.setAttribute('data-theme', theme);
    if (typeof document.querySelectorAll === 'function') {
      for (const meta of document.querySelectorAll('meta[name="theme-color"]')) {
        meta.setAttribute('content', theme === 'dark' ? '#19191b' : '#f5f5f6');
      }
    }
    renderThemeToggle();
    syncReaderFrameTheme();
  }

  function getReaderFrameTheme() {
    if (!readingTools || !readingPreferences || typeof readingTools.frameTheme !== 'function') return theme;
    return readingTools.frameTheme(readingPreferences, theme, getSystemTheme() === 'dark');
  }

  // The article frame is same-origin, so a theme change only flips its root attribute.
  function syncReaderFrameTheme() {
    try {
      const root = readerFrame.contentDocument && readerFrame.contentDocument.documentElement;
      if (root && typeof root.setAttribute === 'function') root.setAttribute('data-theme', getReaderFrameTheme());
    } catch (_error) {
      // The frame may be between documents.
    }
  }

  function applyArticleListMode(nextMode) {
    articleListMode = normalizeArticleListMode(nextMode);
    renderArticleListModeToggle();
    renderArticles();
    renderReader();
  }

  function normalizeLook(value) {
    return value === 'cards' ? 'cards' : 'reeder';
  }

  function getStoredLook() {
    try {
      return normalizeLook(window.localStorage.getItem(lookStorageKey));
    } catch (_error) {
      return 'reeder';
    }
  }

  function setStoredLook(nextLook) {
    try {
      window.localStorage.setItem(lookStorageKey, normalizeLook(nextLook));
    } catch (_error) {
      // Ignore storage failures and keep the in-memory look.
    }
  }

  function isCardsLook() {
    return look === 'cards';
  }

  function noteCardsStoryOpened(itemId) {
    const listKey = getViewQueryKey(activeViewId);
    cardsOpenedStory = { listKey, itemId };
    const layout = getFrontPageLayout();
    if (!layout) return;
    if (frontPagePins?.listKey !== listKey) frontPagePins = { listKey, leads: new Set() };
    // Pages loaded since the last open get their leads pinned too.
    for (const page of layout.pages) frontPagePins.leads.add(page.lead);
  }

  function isCardsStoryOpenedHere(itemId) {
    return cardsOpenedStory?.itemId === itemId && cardsOpenedStory.listKey === getViewQueryKey(activeViewId);
  }

  // Cards shows the cards or the open story, never both.
  function isCardsStoryOpen() {
    return isCardsLook() && readerGrid.getAttribute('data-mobile-pane') === 'reader';
  }

  // Whether the reader can be seen: in Cards only while a story is open over the
  // cards; on a phone not while the list is showing (the reader pane is display:none).
  function isReaderPaneOnScreen() {
    if (isCardsLook()) return isCardsStoryOpen();
    const rect = typeof readerScroll.getBoundingClientRect === 'function' ? readerScroll.getBoundingClientRect() : null;
    return !rect || (rect.width > 0 && rect.height > 0);
  }

  // Whether the list's rows can be seen: not under Home or an open story in Cards.
  function isArticleListOnScreen() {
    return !isCardsLook() || (!cardsHomeShown && !isCardsStoryOpen());
  }

  function applyLook(nextLook) {
    look = normalizeLook(nextLook);
    readerGrid.setAttribute('data-look', look);
    lookToggleButton.setAttribute('aria-pressed', isCardsLook() ? 'true' : 'false');
    lookSelect.value = look;
    if (!isCardsLook()) cardsHomeShown = false;
    cardsScrollMemory = null;
    renderReaderBackButton();
  }

  // Switching keeps the open view and the selected story. On a wide window Cards
  // starts on the cards, with the story still selected behind them. A list whose
  // query differs between the looks (Cards loads a feed newest first) reloads
  // through reconcileArticleQueryBoundary() on this render.
  function changeLook(nextLook) {
    if (normalizeLook(nextLook) === look) return;
    setStoredLook(nextLook);
    applyLook(nextLook);
    if (isCardsLook() && !isNarrowWindow() && readerGrid.getAttribute('data-mobile-pane') === 'reader') setMobilePane('stream', false);
    renderFeeds();
    renderArticles();
    renderReader();
  }

  function normalizeSidebarFilter(value) {
    return value === 'unread' ? 'unread' : 'all';
  }

  function getStoredSidebarFilter() {
    try {
      return normalizeSidebarFilter(window.localStorage.getItem(sidebarFilterStorageKey));
    } catch (_error) {
      return 'all';
    }
  }

  function setStoredSidebarFilter(nextFilter) {
    try {
      window.localStorage.setItem(sidebarFilterStorageKey, normalizeSidebarFilter(nextFilter));
    } catch (_error) {
      // Ignore storage failures and keep the in-memory filter.
    }
  }

  function applySidebarFilter(nextFilter) {
    sidebarFilter = normalizeSidebarFilter(nextFilter);
    const unreadOnly = sidebarFilter === 'unread';
    if (sidebarUnreadFilterButton) {
      sidebarUnreadFilterButton.setAttribute('aria-pressed', unreadOnly ? 'true' : 'false');
      sidebarUnreadFilterButton.setAttribute('title', unreadOnly ? 'Show all feeds' : 'Hide read feeds');
    }
  }

  function changeSidebarFilter(nextFilter) {
    const normalized = normalizeSidebarFilter(nextFilter);
    if (normalized === sidebarFilter) return;
    setStoredSidebarFilter(normalized);
    applySidebarFilter(normalized);
    renderFeeds();
  }

  function isNarrowWindow() {
    return typeof window.matchMedia === 'function' && window.matchMedia('(max-width: 760px)').matches;
  }

  // In Cards the back button names the list the story came from.
  function renderReaderBackButton() {
    const title = isCardsLook() ? getActiveView()?.title || 'Articles' : 'Articles';
    readerBackButton.textContent = title;
    readerBackButton.setAttribute('title', isCardsLook() ? 'Back to ' + title : 'Articles');
  }

  // Back from a story in Cards: the cards come back where they were scrolled.
  function returnToCards() {
    const memory = cardsScrollMemory;
    cardsScrollMemory = null;
    setMobilePane('stream', false);
    if (memory && memory.identity === renderedArticleListIdentity) restoreArticleScrollTop(memory.scrollTop);
    const card = findArticleRowButton(selectedItemId, getSelectedCopyKey());
    if (card && typeof card.focus === 'function') card.focus();
    else if (typeof articlesHeading.focus === 'function') articlesHeading.focus();
  }

  // Each folder's colour: assigned over every folder so they do not share one.
  function getFolderColorIndex(folderId) {
    if (folderColorCache.views !== views) {
      const ids = getFolderViews().map((view) => view.id);
      const indices = client.assignFolderColorIndices(ids);
      folderColorCache = { views, indices: new Map(ids.map((id, index) => [id, indices[index]])) };
    }
    return folderColorCache.indices.get(folderId) ?? getKickerColorIndex(folderId);
  }

  function getKickerColorIndex(key) {
    if (!kickerColorIndices.has(key)) kickerColorIndices.set(key, client.kickerColorIndex(key));
    return kickerColorIndices.get(key);
  }

  function kickerColor(index) {
    return 'var(--kicker-' + (index + 1) + ')';
  }

  // A list's card bar: a folder's colour, a feed's folder's colour (its own
  // outside any folder). Smart views have none.
  function getCardBarColor(view) {
    if (view?.kind === 'folder') return kickerColor(getFolderColorIndex(view.id));
    if (view?.kind === 'feed') return kickerColor(view.parentId ? getFolderColorIndex(view.parentId) : getKickerColorIndex(view.streamId));
    return null;
  }

  function showCardsHome() {
    if (!isCardsLook()) return;
    editorialOpenId++;
    cardsHomeShown = true;
    cardsScrollMemory = null;
    setMobilePane('stream', false);
    renderFeeds();
    renderArticles();
  }

  // Today's date (short on Home, long on a masthead), then the unread count when there is one.
  function formatCardsDateline(unreadCount, length) {
    return new Date().toLocaleDateString(undefined, { weekday: length, month: length, day: 'numeric' }) +
      (unreadCount > 0 ? ' · ' + unreadCount + ' new' : '');
  }

  // Home: a tile per view (as on iOS, Unread and All items get none), then a
  // tile per folder with its first feeds. No counts: the sidebar has them.
  function getCardsHomeContent() {
    const today = views.find((view) => view.kind === 'today');
    return {
      dateline: formatCardsDateline(today?.unreadCount, 'short'),
      views: ['recommended', 'starred', 'saved', 'today', 'last-7-days']
        .map((kind) => views.find((candidate) => candidate.kind === kind))
        .filter(Boolean)
        .map((view) => ({ id: view.id, kind: view.kind, title: view.title })),
      folders: getVisibleFolderViews().map((folderView) => ({
        id: folderView.id,
        title: folderView.title,
        bar: kickerColor(getFolderColorIndex(folderView.id)),
        feeds: getVisibleChildFeedViews(folderView.id).slice(0, 4).map((feedView) => ({ title: feedView.title, iconUrl: feedView.iconUrl || '' })),
      })),
    };
  }

  // Each unread refresh renders the sidebar and so Home: the tiles are only
  // rebuilt when what they show changed, so focus and loaded icons stay put.
  function renderCardsHome() {
    const shown = isCardsLook() && cardsHomeShown;
    cardsHome.classList.toggle('hidden', !shown);
    if (!shown) return;
    const content = getCardsHomeContent();
    const signature = JSON.stringify(content);
    if (signature === cardsHomeSignature) return;
    cardsHomeSignature = signature;
    const focusedViewId = isFocusWithin([cardsHome]) ? document.activeElement?.dataset?.viewId : null;
    clearElement(cardsHome);
    const inner = createNode('div', { classNames: ['cards-home-inner'] });
    inner.appendChild(createNode('p', { classNames: ['cards-home-dateline'], text: content.dateline }));
    const viewTiles = createNode('ul', { classNames: ['list-reset', 'cards-home-views'], attributes: { 'aria-label': 'Views' } });
    for (const view of content.views) {
      const tile = createNode('button', { classNames: ['cards-home-tile'], attributes: { type: 'button', 'data-view-id': view.id, 'data-view-kind': view.kind } });
      tile.appendChild(createNode('span', { classNames: ['cards-home-tile-icon'], attributes: { 'aria-hidden': 'true' } }));
      tile.appendChild(createNode('span', { classNames: ['cards-home-tile-title'], text: view.title }));
      tile.addEventListener('click', () => { void selectView(view.id); });
      const item = createNode('li');
      item.appendChild(tile);
      viewTiles.appendChild(item);
    }
    inner.appendChild(viewTiles);
    if (content.folders.length > 0) {
      const folderTiles = createNode('ul', { classNames: ['list-reset', 'cards-home-folders'], attributes: { 'aria-label': 'Folders' } });
      for (const folderView of content.folders) {
        const tile = createNode('button', { classNames: ['cards-home-folder'], attributes: { type: 'button', 'data-view-id': folderView.id, 'data-view-kind': 'folder' } });
        tile.style.setProperty('--bar', folderView.bar);
        tile.appendChild(createNode('span', { classNames: ['cards-home-folder-name'], text: folderView.title }));
        const feeds = createNode('span', { classNames: ['cards-home-folder-feeds'] });
        for (const feedView of folderView.feeds) {
          const feed = createNode('span', { classNames: ['cards-home-folder-feed'] });
          if (feedView.iconUrl) feed.appendChild(createNode('img', { classNames: ['feed-icon'], attributes: { src: feedView.iconUrl, alt: '', width: '16', height: '16', loading: 'lazy' } }));
          else feed.appendChild(createNode('span', { classNames: ['feed-icon', 'is-placeholder'], attributes: { 'aria-hidden': 'true' } }));
          feed.appendChild(createNode('span', { classNames: ['cards-home-folder-feed-title'], text: feedView.title }));
          feeds.appendChild(feed);
        }
        tile.appendChild(feeds);
        tile.addEventListener('click', () => { void selectView(folderView.id); });
        const item = createNode('li');
        item.appendChild(tile);
        folderTiles.appendChild(item);
      }
      inner.appendChild(folderTiles);
    }
    cardsHome.appendChild(inner);
    if (focusedViewId) {
      const tile = [...cardsHome.querySelectorAll('button')].find((button) => button.dataset.viewId === focusedViewId);
      if (tile && typeof tile.focus === 'function') tile.focus();
    }
  }

  // Whether focus is inside one of these elements.
  function isFocusWithin(roots) {
    for (let node = document.activeElement; node; node = node.parentElement) {
      if (roots.includes(node)) return true;
    }
    return false;
  }

  // The sidebar's Home row, in Cards only.
  function renderHomeRow() {
    clearElement(homeList);
    if (!isCardsLook() || views.length === 0) return;
    const button = createNode('button', {
      classNames: ['list-button', cardsHomeShown ? 'is-active' : ''],
      attributes: { type: 'button', 'data-view-kind': 'home', 'data-home': 'true', ...(cardsHomeShown ? { 'aria-current': 'page' } : {}) },
    });
    const row = createNode('span', { classNames: ['feed-row'] });
    const titleGroup = createNode('span', { classNames: ['feed-title-line'] });
    titleGroup.appendChild(createNode('span', { classNames: ['feed-title'], text: 'Home' }));
    row.appendChild(titleGroup);
    button.appendChild(row);
    button.addEventListener('click', showCardsHome);
    const item = createNode('li');
    item.appendChild(button);
    homeList.appendChild(item);
  }

  function startValidation() {
    activeValidationId += 1;
    return activeValidationId;
  }

  function cancelPendingValidation() {
    activeValidationId += 1;
  }

  function isActiveValidation(validationId) {
    return validationId === activeValidationId;
  }

  function cancelViewLoads() {
    activeViewRequestId += 1;
  }

  function cancelContentLoads() {
    activeContentRequestId += 1;
    refreshInFlightContentIds();
  }

  function getArticleQuery(viewId = activeViewId) {
    if (editorial.isView(viewId)) return { q: '', filter: 'all' };
    const view = views.find((candidate) => candidate.id === viewId);
    // Read It Later: every filter and sort is a server query over the whole saved list.
    if (view?.kind === 'saved') return { q: articleSearchQuery, filter: savedFilters.status === 'archive' ? 'read' : 'unread',
      sort: savedFilters.sort, kind: savedFilters.kind, length: savedFilters.length };
    const query = { q: articleSearchQuery, filter: view?.kind === 'unread' ? 'unread' :
      view?.kind === 'recent' ? 'read' : articleReadFilter, sort: getListSortOrder(view),
      ...(articleKindFilter !== 'all' ? { kind: articleKindFilter } : {}),
      ...(articleLengthFilter !== 'any' ? { length: articleLengthFilter } : {}) };
    if(view?.kind==='recommended')query.recommendationEpoch=recommendationEpoch;
    // The window is part of the query, so a new local day starts a new list.
    if (view?.kind === 'last-7-days' || (view?.kind === 'today' && (articleSearchQuery || articleReadFilter !== 'all' || articleKindFilter !== 'all' || articleSortOrder !== 'newest'))) {
      query.dayBounds = viewDayBounds.get(view.id) || client.getViewDayBounds(view);
    }
    return query;
  }

  function getListSortOrder(view) {
    if (view?.kind === 'recommended') return recommendationSort;
    return isSectionedList(view) ? 'newest' : articleSortOrder;
  }

  // A folder's sections, and in Cards a feed's days, are its order: it has no
  // Sort control and its stories load newest first.
  function isSectionedList(view) {
    return view?.kind === 'folder' || (view?.kind === 'feed' && isCardsLook());
  }

  function getViewQueryKey(viewId) {
    return JSON.stringify([viewId, getArticleQuery(viewId)]);
  }

  function getKeptItemIds(state) {
    return state && keptItemIds.queryKey === state.queryKey && state.queryKey === getViewQueryKey(activeViewId)
      ? keptItemIds.ids : null;
  }

  function getViewItemComparator(state) {
    const sort = state.query.sort;
    if (views.find((view) => view.id === state.viewId)?.kind === 'recommended') {
      if (sort === 'score') return (left, right) => (recommendationDetails.get(right)?.score || 0) - (recommendationDetails.get(left)?.score || 0);
      if (sort === 'recommended') return (left, right) => (recommendationDetails.get(left)?.rank || 0) - (recommendationDetails.get(right)?.rank || 0);
    }
    if (sort === 'shortest' || sort === 'longest') {
      // Matches the server: unknown lengths last, then length, then id.
      const sign = sort === 'shortest' ? 1 : -1;
      const minutes = (id) => (loadedItemsById[id] ? client.savedLengthMinutes({ ...loadedItemsById[id], estimatedWordCount: null }) : null);
      return (left, right) => {
        const a = minutes(left), b = minutes(right);
        if (a === null || b === null) return a === b ? sign * (Number(left) - Number(right)) : a === null ? 1 : -1;
        return sign * (a - b) || sign * (Number(left) - Number(right));
      };
    }
    const direction = sort === 'oldest' ? -1 : 1;
    return (left, right) => direction *
      ((loadedItemsById[right]?.published || 0) - (loadedItemsById[left]?.published || 0) || Number(right) - Number(left));
  }

  // Reinserts kept rows that a membership rebuild dropped, at their sorted
  // position. A row sorting past an unfinished page waits for that page.
  function withKeptItemIds(state, ids, continuation) {
    const kept = getKeptItemIds(state);
    if (!kept?.size) return ids;
    const result = [...ids];
    const present = new Set(result);
    const compare = getViewItemComparator(state);
    for (const keptId of kept) {
      if (present.has(keptId)) continue;
      const index = result.findIndex((id) => compare(keptId, id) < 0);
      if (index === -1 && continuation) continue;
      result.splice(index === -1 ? result.length : index, 0, keptId);
      present.add(keptId);
    }
    return result;
  }

  // Deliberate list events re-filter the snapshot: kept rows leave the list,
  // and an open kept article stays in the reader as a held selection.
  function clearKeptItemIds() {
    const { queryKey, ids } = keptItemIds;
    keptItemIds = { queryKey: '', ids: new Set() };
    const state = ids.size ? viewStates.get(queryKey) : null;
    if (!state) return;
    state.itemIds = state.itemIds.filter((id) => !ids.has(id));
    for (const id of ids) { state.locallyRemovedIds.add(id); state.confirmedItemIds.delete(id); }
    if (state.queryKey !== getViewQueryKey(activeViewId)) return;
    itemIds = itemIds.filter((id) => !ids.has(id));
    if (ids.has(selectedItemId)) heldReaderArticle = { itemId: selectedItemId, viewId: activeViewId, queryKey };
  }

  function createViewState(viewId) {
    return {
      viewId, query: getArticleQuery(viewId), queryKey: getViewQueryKey(viewId),
      locallyRemovedIds: new Set(),
      itemIds: [],
      continuation: '',
      hasMembership: false,
      selectedItemId: null,
      scrollTop: 0,
      refreshedAt: 0,
      lengthAutoPages: 0,
      contentLoadedIds: new Set(),
      publicationDates: new Map(),
      windowDay: '',
      windowStart: 0,
      windowNavigation: false,
      windowAnchorId: null,
      confirmedItemIds: new Set(),
      membershipEpoch: 0,
      rootRequestId: 0,
      appliedRootRequestId: 0,
    };
  }

  function getViewState(viewId, create = true) {
    const queryKey = getViewQueryKey(viewId);
    let state = viewStates.get(queryKey);
    if (!state && create) {
      state = createViewState(viewId);
      viewStates.set(queryKey, state);
      while (viewStates.size > 30) {
        const oldestKey = [...viewStates.keys()].find((key) => key !== queryKey && key !== getViewQueryKey(activeViewId));
        if (!oldestKey) break;
        viewStates.delete(oldestKey);
      }
    }
    return state || null;
  }

  function getArticleScrollContainer() {
    return articlesListShell || articlesList;
  }

  function getArticleScrollTop() {
    const container = getArticleScrollContainer();
    return container && typeof container.scrollTop === 'number' ? container.scrollTop : 0;
  }

  function restoreArticleScrollTop(scrollTop) {
    const container = getArticleScrollContainer();
    if (container && typeof scrollTop === 'number' && Number.isFinite(scrollTop)) {
      container.scrollTop = scrollTop;
    }
  }

  function saveActiveViewState() {
    const state = getViewState(activeViewId);
    if (!state) {
      return;
    }

    state.itemIds = [...itemIds];
    state.continuation = nextItemIdsContinuation;
    state.hasMembership = state.hasMembership || itemIds.length > 0;
    state.selectedItemId = selectedItemId && itemIds.includes(selectedItemId) ? selectedItemId : null;
    state.scrollTop = getArticleScrollTop();
  }

  function syncLoadedItemsFromCache() {
    loadedItemsById = {};
    for (const [itemId, item] of articleMetadataCache) {
      loadedItemsById[itemId] = item;
    }
    for (const [itemId, item] of articleCache) {
      loadedItemsById[itemId] = item;
    }
  }

  function createArticleMetadata(item) {
    // First-party responses carry only the body; keep its head as the preview source.
    const bodyContent = item.content && typeof item.content.content === 'string' ? item.content.content : '';
    const summaryContent = item.summary && typeof item.summary.content === 'string' ? item.summary.content : bodyContent;
    const alternateHref =
      item.alternate && item.alternate[0] && typeof item.alternate[0].href === 'string'
        ? item.alternate[0].href
        : '';
    return {
      id: item.id,
      title: item.title || 'Untitled article',
      published: item.published,
      categories: item.categories,
      origin: item.origin ? { title: item.origin.title, streamId: item.origin.streamId } : undefined,
      alternate: alternateHref ? [{ href: alternateHref }] : undefined,
      summary: summaryContent ? { content: summaryContent.slice(0, 4000) } : undefined,
      wordCount: item.wordCount,
      estimatedWordCount: item.estimatedWordCount,
      mediaKind: item.mediaKind,
      durationSeconds: item.durationSeconds,
      extractionState: item.extractionState,
      imageUrl: item.imageUrl,
      siteName: item.siteName,
      author: item.author,
      nativeId: item.nativeId,
      contentVersion: item.contentVersion,
      // Read from the body by the server; kept here so the row keeps its
      // Paywall label while the body is not in memory.
      isPaywalled: item.isPaywalled,
    };
  }

  function trimArticleMetadataCache() {
    if (articleMetadataCache.size <= MAX_CACHED_ARTICLE_METADATA) {
      return;
    }

    const protectedIds = new Set(getVisibleItemIds());
    if (selectedItemId) {
      protectedIds.add(selectedItemId);
    }

    while (articleMetadataCache.size > MAX_CACHED_ARTICLE_METADATA) {
      const evictableId = [...articleMetadataCache.keys()].find((itemId) => !protectedIds.has(itemId));
      const itemId = evictableId || articleMetadataCache.keys().next().value;
      if (!itemId) {
        break;
      }
      articleMetadataCache.delete(itemId);
      if (!articleCache.has(itemId)) {
        delete loadedItemsById[itemId];
        articleStateMutations.delete(itemId);
      }
    }
  }

  function trimArticleCache() {
    if (articleCache.size <= MAX_CACHED_ARTICLES) {
      return;
    }

    const protectedIds = new Set(getVisibleItemIds());
    if (selectedItemId) {
      protectedIds.add(selectedItemId);
    }

    while (articleCache.size > MAX_CACHED_ARTICLES) {
      const evictableId = [...articleCache.keys()].find((itemId) => !protectedIds.has(itemId));
      const itemId = evictableId || articleCache.keys().next().value;
      if (!itemId) {
        break;
      }
      articleCache.delete(itemId);
      const metadata = articleMetadataCache.get(itemId);
      if (metadata) {
        loadedItemsById[itemId] = metadata;
      } else {
        delete loadedItemsById[itemId];
        articleStateMutations.delete(itemId);
      }
    }
  }

  function mergeArticleIntoCache(item, generation = accountGeneration, stateMutationId = articleStateMutationId) {
    if (generation !== accountGeneration || !item || !item.id) {
      return null;
    }

    const itemId = client.normalizeBrowserItemId(String(item.id));
    if (!itemId) {
      return null;
    }

    // Older body responses must not overwrite either local state mutation.
    const mutations = articleStateMutations.get(itemId);
    for (const field of ['read', 'starred']) {
      if (mutations?.[field]?.version > stateMutationId) {
        item = withArticleState(item, field, mutations[field].target);
      }
    }

    // Some sources (For You, the offline store) omit length fields; keep
    // what an earlier copy of the same article knew.
    const known = articleCache.get(itemId) || articleMetadataCache.get(itemId);
    if (known) {
      const carried = {};
      for (const field of ['wordCount', 'mediaKind', 'durationSeconds', 'nativeId']) {
        if (item[field] === undefined && known[field] !== undefined) carried[field] = known[field];
      }
      if (Object.keys(carried).length) item = { ...item, ...carried };
    }
    // Estimate once per body so list renders never rescan it.
    const body = item.content && typeof item.content.content === 'string' && item.content.content
      ? item.content.content
      : item.summary && typeof item.summary.content === 'string' ? item.summary.content : '';
    if (body && typeof item.estimatedWordCount !== 'number') item = { ...item, estimatedWordCount: client.countWordsInHtml(body) };
    articleMetadataCache.delete(itemId);
    articleMetadataCache.set(itemId, createArticleMetadata(item));
    articleCache.delete(itemId);
    articleCache.set(itemId, item);
    loadedItemsById[itemId] = item;
    trimArticleMetadataCache();
    trimArticleCache();
    return itemId;
  }

  // List fields without a body (For You's content=none): the row can be
  // filtered and ranked now, and its body loads when the row is shown.
  function mergeArticleMetadataIntoCache(item, generation = accountGeneration, stateMutationId = articleStateMutationId) {
    if (generation !== accountGeneration || !item || !item.id) return null;
    const itemId = client.normalizeBrowserItemId(String(item.id));
    if (!itemId) return null;
    const mutations = articleStateMutations.get(itemId);
    for (const field of ['read', 'starred']) {
      if (mutations?.[field]?.version > stateMutationId) item = withArticleState(item, field, mutations[field].target);
    }
    const known = articleMetadataCache.get(itemId);
    if (known) {
      const carried = {};
      // The preview, picture, site name and paywall flag come from the body:
      // keep them while the server still reports the version they were read from.
      const sameBody = known.contentVersion != null && String(known.contentVersion) === String(item.contentVersion);
      const fields = ['wordCount', 'estimatedWordCount', 'mediaKind', 'durationSeconds', 'nativeId',
        ...(sameBody ? ['summary', 'imageUrl', 'siteName', 'extractionState', 'isPaywalled'] : [])];
      for (const field of fields) {
        if (item[field] === undefined && known[field] !== undefined) carried[field] = known[field];
      }
      if (Object.keys(carried).length) item = { ...item, ...carried };
    }
    articleMetadataCache.delete(itemId);
    articleMetadataCache.set(itemId, createArticleMetadata(item));
    // The body is not cached (or no longer current): every view must load it
    // again when the row is shown, and an open article stops showing the old one.
    for (const state of viewStates.values()) state.contentLoadedIds?.delete(itemId);
    loadedItemsById[itemId] = articleCache.get(itemId) || articleMetadataCache.get(itemId);
    trimArticleMetadataCache();
    return itemId;
  }

  // Record loaded bodies against every view that lists them. Runs once per
  // response so membership is scanned per chunk, not per article.
  function markContentLoaded(loadedIds) {
    if (loadedIds.length === 0) return;
    const windowStates = new Set(['today', 'last-7-days'].map((viewId) => getViewState(viewId, false)).filter(Boolean));
    for (const state of viewStates.values()) {
      const memberIds = new Set(state.itemIds);
      for (const itemId of loadedIds) {
        if (!memberIds.has(itemId)) continue;
        state.contentLoadedIds.add(itemId);
        if (windowStates.has(state)) {
          const published = articleCache.get(itemId)?.published;
          if (typeof published === 'number' && Number.isFinite(published)) state.publicationDates.set(itemId, published);
        }
      }
    }
  }

  // Membership refs carry the server's read/star flags; apply them to cached
  // copies unless a newer local mutation already owns that field.
  function applyItemRefStates(itemRefs, stateMutationId) {
    for (const itemRef of itemRefs || []) {
      if (!itemRef || (typeof itemRef.read !== 'boolean' && typeof itemRef.starred !== 'boolean')) continue;
      const itemId = String(itemRef.id);
      const mutations = articleStateMutations.get(itemId);
      // Also tracked for stories this page held no copy of when they changed.
      const newerLocalRead = forYouReadVersions.get(itemId)?.version > stateMutationId;
      for (const field of ['read', 'starred']) {
        if (typeof itemRef[field] !== 'boolean' || mutations?.[field]?.version > stateMutationId ||
            (field === 'read' && newerLocalRead)) continue;
        if (field === 'read') recordForYouReadState(itemId, itemRef.read);
        for (const cache of [articleCache, articleMetadataCache]) {
          const item = cache.get(itemId);
          if (item && getArticleState(item, field) !== itemRef[field]) cache.set(itemId, withArticleState(item, field, itemRef[field]));
        }
      }
      const current = articleCache.get(itemId) || articleMetadataCache.get(itemId);
      if (current) loadedItemsById[itemId] = current;
    }
  }

  // A body is reusable only when the server reports the version we cached.
  // Missing versions (older servers, evicted bodies) mean "unknown": fetch.
  function needsBodyRefresh(itemRef) {
    const cached = articleCache.get(String(itemRef.id));
    if (!cached) return true;
    const version = itemRef.contentVersion;
    return version === undefined || version === null || cached.contentVersion === undefined || cached.contentVersion === null ||
      String(cached.contentVersion) !== String(version);
  }

  function clearAccountCache() {
    editorial.reset();
    persistReadingData();
    clearTimeout(readerSyncTimer);
    sharedReader = null;
    if (localReadingSettings) {
      readingPreferences = localReadingSettings.preferences;
      autoReadSelect.value = autoReadPolicy = localReadingSettings.policy;
      showReadingTimeCheckbox.checked = showReadingTime = localReadingSettings.time;
      for (const key of readingFields) document.getElementById('reading-'+key).value = String(readingPreferences[key]);
      applyReaderMeasure();
      localReadingSettings = null;
    }
    pendingNotificationAction=null;document.getElementById('notification-confirm-button').disabled=false;document.getElementById('notification-action-panel').classList.add('hidden');
    if(offlineLibrary)offlineLibrary.close();offlineLibrary=null;offlineOpening=null;offlineSession=false;offlineBusy=false;offlineQueuedCount=0;offlineEnableButton.disabled=false;offlineSyncButton.disabled=false;
    if(notificationPanel)notificationPanel.destroy();notificationPanel=null;
    offlineStatus.textContent='Offline storage has not been enabled for this account.';

    readingRenderRequest++; preparedReaderKey=''; readingAccountHash=''; readingIdentityPromise=null; readingData={modes:{},positions:{}};
    if(positionSaveTimer) clearTimeout(positionSaveTimer); positionSaveTimer=null; pendingReaderPosition=null; consentItemId=null;
    extractedArticles.clear(); previewImages.clear();
    for(const url of readingObjectURLs) URL.revokeObjectURL(url); readingObjectURLs.clear();
    frameObjectURLs.clear();visiblePreviewSources.clear();
    zoomPanel.classList.add('hidden'); zoomImage.setAttribute('src','');
    closeLinkContextMenu(false); hideToast(); inFlightSaves.clear(); savedExtractionJobs.clear(); savedExtractionErrors.clear(); pendingSavedRemoval = null;
    hideTranscript(); transcriptStates.clear(); if (transcriptFetchAbort) transcriptFetchAbort.abort(); transcriptFetchAbort = null;

    if (personalizationService) personalizationService.destroy();
    personalizationService = null; personalizationPanel = null; pendingFeedback = null;
    recommendationEpoch++; recommendationExclusions.clear(); recommendationDetails.clear(); recommendationSort = 'recommended';
    forYouPool = null; forYouPoolRequest = null; if (forYouPoolTimer) clearTimeout(forYouPoolTimer); forYouPoolTimer = null;
    forYouPoolRetryAt = 0; forYouPoolLoads.clear(); forYouReadVersions.clear();
    closeLibraryPanel();
    accountGeneration += 1;
    keyboardRevealSelection = null;
    pendingArticleMutation = null;
    readerActionTarget = '';
    readerActionSelectionId += 1;
    readerActionMessage = '';
    articleStateMutations.clear();
    undoArticleMutation = null;
    heldReaderArticle = null;
    keptItemIds = { queryKey: '', ids: new Set() };
    readyReaderItemId = null;
    manuallyUnreadItemIds.clear();
    passedOverStories.clear();
    readerOpenedItemIds.clear();
    shownReaderItemId = null;
    autoReadAttempt = '';
    queuedAutoRead = null;
    articleQueryStatus.textContent = '';
    articleSearchQuery = '';
    articleReadFilter = 'all';
    articleKindFilter = 'all';
    articleLengthFilter = 'any';
    articleSortOrder = 'newest';
    expandedFolderSections.clear();
    viewDayBounds.clear();
    fullRowIdsByList.clear();
    articleSearchInput.value = '';
    activeLoadedQueryKey = '';
    queuedQueryReload = null;
    unreadCountRequestId += 1;
    inFlightUnreadCountRequest = null;
    subscriptions = [];
    inFlightNavigationRequest = null;
    activeItemIdsPageRequest = null;
    activeViewRequestId += 1;
    activeContentRequestId += 1;
    inFlightContentIds = [];
    for (const job of contentRequestQueue) {
      job.resolve([]);
    }
    contentRequestQueue = [];
    for (const job of activeContentRequestJobs) {
      job.controller.abort();
    }
    // Keep cancelled jobs counted until their network promises settle so a
    // new session cannot exceed the request limit if cancellation is delayed.
    articleCache.clear();
    articleMetadataCache.clear();
    viewStates.clear();
    inFlightMembershipRequests.clear();
    inFlightContentRequests.clear();
  }

  function beginAuthenticatedSession(token, accountHash) {
    if (session.token !== token) {
      clearAccountCache();
    }
    session = client.createSessionFromToken(token, accountHash || null);
  }

  function startStatusRequest() {
    activeStatusRequestId += 1;
    return activeStatusRequestId;
  }

  function cancelStatusLoads() {
    activeStatusRequestId += 1;
  }

  function getAuthorizationHeader() {
    return session.token ? { Authorization: 'GoogleLogin auth=pigeon/' + session.token } : {};
  }

  async function authenticatedFetch(input, init) {
    if (!session.token) {
      setLoggedOut('Session expired.');
      throw new Error('Missing session token');
    }

    const requestGeneration = accountGeneration;
    const requestToken = session.token;
    const response = await fetch(input, {
      ...init,
      headers: {
        ...(init && init.headers ? init.headers : {}),
        ...getAuthorizationHeader(),
        'X-Pigeon-Client': client.PIGEON_CLIENT_ID,
      },
    });

    if (response.status === 401 && requestBelongsToCurrentSession(requestGeneration, requestToken)) {
      expireSession();
      throw new Error('Unauthorized');
    }

    return response;
  }

  async function onlineAuthenticatedJson(input, init) {
    const response = await authenticatedFetch(input, init);
    if (!response.ok) {
      const error=new Error('Request failed: ' + response.status);error.status=response.status;throw error;
    }
    return response.json();
  }

  // Reading log: which cards were on screen, and how the opened article was
  // read. Sends are fire-and-forget; a failure is dropped and never reaches
  // the UI, so logging cannot get in the way of reading.
  const readingMeter = client.createReadingMeter();
  let renderedArticleCards = [];
  let impressionSession = null;
  let pendingImpressions = [];
  let pendingKeyboardOpen = null;
  let pendingKeyboardWindowStep = null;
  let restoredReaderScrollTop = null;
  let readingLogTicks = 0;
  let readingLogHiddenAt = 0;

  function sendReadingEvents(path, events) {
    if (events.length === 0 || session.status !== 'authenticated' || !session.token || window.navigator?.onLine === false) return;
    try {
      void fetch(path, {
        method: 'POST',
        keepalive: true,
        headers: { 'Content-Type': 'application/json', ...getAuthorizationHeader(), 'X-Pigeon-Client': client.PIGEON_CLIENT_ID },
        body: JSON.stringify({ events }),
      }).catch(() => {});
    } catch (_error) {
      // Dropped: see above.
    }
  }

  function sendEngagementEvent(event) {
    const events = [{ id: crypto.randomUUID(), occurredAt: new Date().toISOString(), ...event }];
    const pending = event.type === 'explicit_open' && editorial.beforeRead(loadedItemsById[event.itemId]?.nativeId);
    if (!pending) return sendReadingEvents('/api/v1/engagement', events);
    const generation = accountGeneration, token = session.token;
    void pending.then(() => {
      if (requestBelongsToCurrentSession(generation, token)) sendReadingEvents('/api/v1/engagement', events);
    });
  }

  function flushImpressions() {
    const events = pendingImpressions;
    pendingImpressions = [];
    sendReadingEvents('/api/v1/reading-log', events);
  }

  function sampleImpressions(now) {
    const logView = client.readingLogView(getActiveView(), Boolean(articleSearchQuery));
    const container = getArticleScrollContainer();
    if (!logView || session.status !== 'authenticated' || document.visibilityState === 'hidden' || !isArticleListOnScreen() ||
        !container || typeof container.getBoundingClientRect !== 'function') {
      if (impressionSession) impressionSession.since = {};
      return;
    }
    // One session per showing of a list: a new view, search, filter or sort starts over.
    const key = getViewQueryKey(activeViewId);
    if (!impressionSession || impressionSession.key !== key) {
      impressionSession = { key, id: crypto.randomUUID(), since: {}, logged: {} };
    }
    const viewport = container.getBoundingClientRect();
    // A story shown twice (a folder's Today and its feed section) is visible
    // while either copy is, and keeps the position of its first appearance.
    const visible = [];
    const seen = new Set();
    for (const card of renderedArticleCards) {
      if (!loadedItemsById[card.id] || typeof card.node.getBoundingClientRect !== 'function') continue;
      const rect = card.node.getBoundingClientRect();
      if (rect.top >= viewport.bottom) break;
      if (!seen.has(card.id) && client.isHalfVisible(rect.top, rect.bottom, viewport.top, viewport.bottom)) {
        seen.add(card.id);
        visible.push({ id: card.id, position: card.position });
      }
    }
    for (const card of client.advanceImpressions(impressionSession, visible, now)) queueImpression(card, logView, now);
    if (pendingImpressions.length >= 50) flushImpressions();
  }

  function queueImpression(card, logView, now) {
    const metadata = {};
    if (logView.stream) metadata.stream = logView.stream;
    const recommendation = logView.view === 'for-you' ? recommendationDetails.get(card.id) : null;
    if (recommendation?.discovery?.exploring) metadata.exploring = true;
    if (typeof recommendation?.score === 'number') metadata.score = recommendation.score;
    if (typeof recommendation?.rank === 'number') metadata.rank = recommendation.rank;
    // Position says nothing about the ranker once the reader re-sorts For You.
    if (logView.view === 'for-you' && recommendationSort !== 'recommended') metadata.sort = recommendationSort;
    // Compact read rows are shorter, so more fit on screen, and Cards lays
    // stories out in cards: mark both so the report can keep row shape apart
    // from reading behaviour.
    const rendered = renderedArticleCards.find((candidate) => candidate.id === card.id);
    if (rendered?.node.classList.contains('is-compact')) metadata.row = 'compact';
    else if (rendered?.row) metadata.row = rendered.row;
    // In a folder: the section that showed the story first.
    if (rendered?.section) metadata.section = rendered.section;
    pendingImpressions.push({
      id: crypto.randomUUID(), itemId: card.id, type: 'impression', view: logView.view, position: card.position,
      sessionId: impressionSession.id, occurredAt: new Date(now).toISOString(),
      ...(Object.keys(metadata).length > 0 ? { metadata } : {}),
    });
  }

  // A card the reader picks was seen, even when picked within its first second
  // on screen (on a phone the list is already hidden by the time it would count).
  function noteCardChosen(itemId) {
    const now = Date.now();
    sampleImpressions(now);
    const logView = client.readingLogView(getActiveView(), Boolean(articleSearchQuery));
    const card = renderedArticleCards.find((candidate) => candidate.id === itemId);
    if (!logView || !impressionSession || impressionSession.logged[itemId] || !card) return;
    impressionSession.logged[itemId] = true;
    delete impressionSession.since[itemId];
    queueImpression({ id: itemId, position: card.position }, logView, now);
  }

  function isReadingOpenedArticle() {
    const openedId = readingMeter.itemId();
    if (!openedId || openedId !== selectedItemId || readyReaderItemId !== openedId ||
        document.visibilityState === 'hidden' || !isReaderVisible() || !isReaderPaneOnScreen()) return false;
    return true;
  }

  function reportReadingTime(minimumSeconds) {
    const reading = readingMeter.take(minimumSeconds);
    if (!reading) return;
    sendEngagementEvent({
      itemId: reading.itemId, type: 'active_reading', durationSeconds: reading.durationSeconds,
      ...(reading.scrollDepth === null ? {} : { scrollDepth: reading.scrollDepth }),
    });
  }

  // Only an article the reader chose counts as opened: the list also selects
  // its first article by itself, and that must not look like reading. Stepping
  // through articles with the keyboard counts once the reader stays 3 seconds.
  function noteArticleOpened(itemId, fromKeyboard) {
    pendingKeyboardWindowStep = null;
    const now = Date.now();
    if (readingMeter.itemId() === itemId) {
      readingMeter.interact(now);
      return;
    }
    reportReadingTime(1);
    readingMeter.open(itemId, now);
    if (readerOpenedItemIds.size >= 1000) readerOpenedItemIds.delete(readerOpenedItemIds.values().next().value);
    readerOpenedItemIds.add(itemId);
    pendingKeyboardOpen = fromKeyboard ? itemId : null;
    if (!fromKeyboard) sendEngagementEvent({ itemId, type: 'explicit_open' });
  }

  function noteReaderScroll() {
    // Restoring a saved position scrolls the frame too; that is not the reader scrolling.
    if (restoredReaderScrollTop !== null) {
      if (Math.abs(readReaderFrameScrollTop() - restoredReaderScrollTop) < 2) return;
      restoredReaderScrollTop = null;
    }
    readingMeter.interact(Date.now());
    if (readingMeter.itemId() !== selectedItemId || readyReaderItemId !== selectedItemId) return;
    try {
      const frameDocument = readerFrame.contentDocument;
      const height = Math.max(frameDocument?.documentElement?.scrollHeight || 0, frameDocument?.body?.scrollHeight || 0);
      const viewport = readerFrame.contentWindow?.innerHeight || frameDocument?.documentElement?.clientHeight || 0;
      if (!viewport || height <= viewport) return;
      const depth = readingMeter.scroll(Math.round(((readReaderFrameScrollTop() + viewport) / height) * 1000) / 1000);
      if (depth !== null) sendEngagementEvent({ itemId: selectedItemId, type: 'scroll_depth', value: depth, scrollDepth: depth });
    } catch (_error) {
      // The frame may be unavailable while navigating to another article.
    }
  }

  function noteOutboundLink(href, itemId = selectedItemId) {
    const destinationHost = client.outboundLinkHost(href);
    // A link back into Pigeon is not a link out.
    if (destinationHost && destinationHost === client.outboundLinkHost(window.location?.href)) return;
    if (destinationHost && itemId) sendEngagementEvent({ itemId, type: 'outbound_link', destinationHost });
  }

  // Also bound to auxclick for middle-click; a right-click only opens the link menu.
  function handleFrameLinkClick(event) {
    if (event?.button === 2) return;
    noteOutboundLink(event?.target?.closest?.('a[href]')?.getAttribute('href'));
  }

  function flushReadingLog() {
    reportReadingTime(1);
    flushImpressions();
  }

  function readingLogTick() {
    const now = Date.now();
    readingLogTicks += 1;
    const openedId = readingMeter.itemId();
    // The opened article stays the opened article while another one is showing
    // (a view switch, say), so coming back to it keeps counting.
    if (openedId && openedId !== selectedItemId) reportReadingTime(1);
    // A video is watched without touching anything, so it gets 30 minutes
    // before it counts as idle, not two. The player cannot say whether it is paused.
    readingMeter.tick(now, isReadingOpenedArticle(), readerPlayerShell.classList.contains('hidden') ? undefined : 1800000);
    if (pendingKeyboardOpen && pendingKeyboardOpen === openedId && readingMeter.readSeconds() >= 3) {
      sendEngagementEvent({ itemId: openedId, type: 'explicit_open' });
      pendingKeyboardOpen = null;
    }
    reportReadingTime(15);
    sampleImpressions(now);
    if (readingLogTicks % 10 === 0) flushImpressions();
  }

  // Subscriptions minus the Read It Later feed: what feed settings and notifications list.
  function getFeedSubscriptions(){return subscriptions.filter(subscription=>subscription.sourceType!=='saved');}
  // The serialized helpers can contain esbuild's name-preservation calls.
  function __name(target) { return target; }
  let editorialOpenId = 0;
  const editorial = (${createEditorial.toString()})({
    createNode, json: onlineAuthenticatedJson, message: showToast, save: saveEditorialLink, open: openEditorialArticle,
    baseUrl: config.baseUrl || window.location.href,
    normalize: client.normalizeBrowserItemId, list: articlesList, reader: readerCopy,
    menu: document.getElementById('article-actions-menu'), get storage() { return window.localStorage; },
    resetScroll() { restoreArticleScrollTop(0); editorialOpenId++; },
  });

  async function saveEditorialLink(url, story) {
    if (!story || editorial.http(story.originalURL)) return saveLink(url, story?.title);
    // Email-only issues have no external page to extract. Save the rendered
    // body and use the app's notification deep link as the stable address.
    const id = client.normalizeBrowserItemId(story.readerId);
    const generation = accountGeneration, token = session.token;
    try {
      await ensureArticleContent([id]);
      if (!requestBelongsToCurrentSession(generation, token)) return false;
      const item = articleCache.get(id);
      if (item?.nativeId !== story.id || !item.content?.content) throw new Error();
      return saveLink(url, story.title, null, { html: item.content.content, site: story.source });
    } catch {
      if (requestBelongsToCurrentSession(generation, token)) showToast('Could not save the issue. Try again.', 'error');
      return false;
    }
  }

  // A citation can be outside the current stream. Hold it like a notification
  // article so opening it never inserts a row into the underlying collection.
  async function openEditorialArticle(nativeId, readerId, keyboard) {
    const request = ++editorialOpenId;
    const view = activeViewRequestId, generation = accountGeneration, token = session.token;
    const current = () => request === editorialOpenId && view === activeViewRequestId && requestBelongsToCurrentSession(generation, token);
    try {
      if (!readerId) {
        const result = await onlineAuthenticatedJson('/api/v1/library/articles', {
          method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ids: [nativeId] }),
        });
        if (!current()) return;
        readerId = result.articles.find(item => item.id === nativeId)?.readerId;
      }
      if (!readerId) throw new Error();
      const id = client.normalizeBrowserItemId(readerId);
      await ensureArticleContent([id]);
      if (!current()) return;
      const item = articleCache.get(id);
      if (!item || (item.nativeId && item.nativeId !== nativeId)) throw new Error();
      notePassedOverStory(id);
      if (isCardsLook() && !isCardsStoryOpen()) cardsScrollMemory = { identity: renderedArticleListIdentity, scrollTop: getArticleScrollTop() };
      selectedItemId = id;
      noteCardsStoryOpened(id);
      heldReaderArticle = { itemId: id, viewId: activeViewId, queryKey: getViewQueryKey(activeViewId) };
      setMobilePane('reader', true);
      renderArticles();
      renderReader();
      noteArticleOpened(id, keyboard);
      noteReaderShown();
      maybeAutoMarkRead();
    } catch {
      if (current()) showToast('Could not open this article. Try again.', 'error');
    }
  }

  function isOfflineReading(){return Boolean(offlineLibrary&&(offlineSession||window.navigator?.onLine===false));}
  function canReadOfflinePath(input){return String(input).startsWith('/reader/api/0/')||String(input).startsWith('/api/v1/browser/articles?')||String(input).startsWith('/api/v1/browser/articles/count?');}
  async function offlineJSON(input,init) {
    const library=offlineLibrary,generation=accountGeneration,token=session.token;if(!library)throw new Error('Offline storage is unavailable.');
    const guard=()=>{if(library!==offlineLibrary||!requestBelongsToCurrentSession(generation,token))throw new Error('Offline account changed.');};
    const url=new URL(input,config.baseUrl),params=url.searchParams;
    if(url.pathname.endsWith('/subscription/list')) {
      const feeds=await library.feeds();guard();return {subscriptions:feeds.filter(feed=>feed.isActive!==false).map(feed=>({id:feed.streamId,title:feed.title,url:config.baseUrl+'/feed/'+encodeURIComponent(feed.feedKey),sourceUrl:feed.feedURL,sourceType:feed.sourceType,categories:(feed.folders||[]).map(label=>({id:'user/-/label/'+label,label}))}))};
    }
    if(url.pathname.endsWith('/unread-count')) {
      const feeds=await library.feeds();guard();const counts=[];const folders=new Set();
      counts.push({id:'user/-/state/com.google/reading-list',count:(await library.query({filter:'unread',includeSaved:true})).total});
      for(const feed of feeds) {guard();counts.push({id:feed.streamId,count:(await library.query({stream:feed.streamId,filter:'unread'})).total});for(const folder of feed.folders||[])folders.add(folder);}
      for(const folder of folders){guard();counts.push({id:'user/-/label/'+folder,count:(await library.query({stream:'user/-/label/'+folder,filter:'unread'})).total});}
      guard();return {unreadcounts:counts};
    }
    if(url.pathname==='/api/v1/browser/articles/count') {
      const payload=await library.query({stream:params.get('stream')||'all',q:params.get('q')||'',filter:params.get('filter')||'all',kind:params.get('kind')||undefined,length:params.get('length')||undefined,since:params.get('since')||undefined,before:params.get('before')||undefined,limit:1,offset:0});
      guard();return {count:payload.total};
    }
    const savedContents=async(ids)=>{const payload=await library.contents(ids.map(String));guard();return {...payload,items:payload.items.map(item=>({...item,content:item.content||item.summary}))};};
    if(url.pathname.endsWith('/stream/items/contents'))return savedContents(init?.body?.getAll('i')||[]);
    if(url.pathname.endsWith('/stream/contents')||url.pathname.endsWith('/ids')||url.pathname==='/api/v1/browser/articles') {
      const cursor=params.get('continuation')||params.get('c')||'';if(cursor&&!/^offline:\\d+$/.test(cursor))throw new Error('Reload this view to use saved offline articles.');
      const offset=cursor?Number(cursor.slice(8)):0;const limit=Number(params.get('limit')||params.get('n')||50);
      const payload=await library.query({stream:params.get('stream')||params.get('s')||'all',q:params.get('q')||'',filter:params.get('filter')||(params.get('xt')?'unread':'all'),sort:params.get('sort')||'newest',kind:params.get('kind')||undefined,length:params.get('length')||undefined,since:params.get('since')||undefined,before:params.get('before')||undefined,limit,offset});
      guard();const continuation=payload.hasMore?'offline:'+(offset+payload.itemIds.length):'';
      if(url.pathname.endsWith('/stream/contents')) {const saved=await savedContents(payload.itemIds);const byId=new Map(saved.items.map(item=>[client.normalizeBrowserItemId(String(item.id)),item]));
        return {...saved,items:payload.itemIds.map(id=>byId.get(String(id))).filter(Boolean),continuation};}
      return url.pathname.endsWith('/ids')?{itemRefs:payload.itemIds.map(id=>({id})),continuation}:{...payload,continuation};
    }
    throw new Error('This feature requires an online connection.');
  }
  async function authenticatedJson(input,init) {
    const generation=accountGeneration,token=session.token;
    if(isOfflineReading()&&canReadOfflinePath(input))return offlineJSON(input,init);
    try{return await onlineAuthenticatedJson(input,init);}
    catch(error){if(offlineLibrary&&error?.name!=='AbortError'&&!error?.status&&canReadOfflinePath(input)&&requestBelongsToCurrentSession(generation,token)) {
      offlineSession=true;void updateOfflineStatus();return offlineJSON(input,init);
    }throw error;}
  }
  async function openOfflineLibrary(existingOnly) {
    if(offlineLibrary)return offlineLibrary;if(offlineOpening)return offlineOpening;
    const generation=accountGeneration,token=session.token,knownHash=session.accountHash;if(!token||!window.PigeonOffline)throw new Error('Offline storage is unavailable in this browser.');
    const promise=(async()=>{const hash=knownHash||await window.PigeonOffline.accountHash(token);if(!requestBelongsToCurrentSession(generation,token))return null;
      if(existingOnly&&!await window.PigeonOffline.hasAccount(hash))return null;
      if(!requestBelongsToCurrentSession(generation,token))return null;
      const library=await window.PigeonOffline.create({token,accountHash:hash,getSessionKey:()=>accountGeneration+':'+session.token,authenticatedJson:onlineAuthenticatedJson,
        onProgress:progress=>{if(requestBelongsToCurrentSession(generation,token))offlineStatus.textContent='Saving offline metadata… '+progress.changes+' changes.';},
        onError:error=>{if(requestBelongsToCurrentSession(generation,token))offlineStatus.textContent=error.message;}});
      if(!requestBelongsToCurrentSession(generation,token)){library.close();return null;}offlineLibrary=library;return library;})();
    offlineOpening=promise;try{return await promise;}finally{if(offlineOpening===promise)offlineOpening=null;}
  }
  async function updateOfflineStatus() {
    const library=offlineLibrary,generation=accountGeneration,token=session.token;if(!library)return;
    try {const stats=await library.stats();if(library!==offlineLibrary||!requestBelongsToCurrentSession(generation,token))return;
      offlineQueuedCount=stats.pending;renderOfflineBanner();
      offlineStatus.textContent=(isOfflineReading()?'Offline · ':'')+stats.articles+' locally saved articles; '+stats.savedBodies+' bodies; '+stats.pending+' pending edits; '+Math.round(stats.bodyBytes/1024)+' KB. '+(stats.lastSync?'Last sync '+stats.lastSync+'.':'Not synced yet.');
    }catch(error){if(library===offlineLibrary)offlineStatus.textContent=error.message;}
  }
  async function syncOfflineLibrary(downloadBodies) {
    void sharedReader?.sync();
    if(offlineBusy)return;const generation=accountGeneration,token=session.token;offlineBusy=true;offlineEnableButton.disabled=true;offlineSyncButton.disabled=true;
    const current=()=>requestBelongsToCurrentSession(generation,token);
    try {const library=await openOfflineLibrary(!downloadBodies);if(!library||!current())return;
      if(!window.navigator?.serviceWorker||!window.caches)throw new Error('This browser cannot save the app for offline reload.');
      await window.navigator.serviceWorker.register('/app/sw.js',{scope:'/'});
      let readyTimer;try {await Promise.race([window.navigator.serviceWorker.ready,new Promise((_,reject)=>{readyTimer=setTimeout(()=>reject(new Error('Offline app setup timed out. Retry online.')),15000);})]);}finally{clearTimeout(readyTimer);}
      if(!current())return;
      const shell=await (await window.caches.open('pigeon-public-shell-v2')).match(new URL('/',config.baseUrl).href);
      if(!shell||shell.status!==200||!shell.headers.get('Content-Type')?.includes('text/html'))throw new Error('The app shell has not been saved. Reload online and retry before relying on offline reload.');
      const replay=await library.replay();if(!current())return;if(replay.pending)throw new Error('Some pending changes were not confirmed. Retry sync before continuing.');
      await library.sync();if(!current())return;
      if(downloadBodies) {let offset=0;while(current()) {
        const page=await library.query({limit:200,offset});const saved=await library.contents(page.itemIds);const missing=saved.items.filter(item=>!item.offlineSaved).map(item=>client.normalizeBrowserItemId(item.id));
        for(let start=0;start<missing.length;start+=20){if(!current())return;const form=new FormData();for(const id of missing.slice(start,start+20))form.append('i',id);
          const payload=await onlineAuthenticatedJson('/reader/api/0/stream/items/contents',{method:'POST',body:form});await library.storeBodies(payload.items);offlineStatus.textContent='Saving article bodies… '+(offset+start+Math.min(20,missing.length-start))+' checked.';}
        offset+=page.itemIds.length;if(!page.hasMore)break;
      }}
      offlineSession=false;inFlightMembershipRequests.clear();viewStates.clear();await loadSubscriptionsAndUnreadCounts({forceUnread:true});await updateOfflineStatus();
    }catch(error){if(current())offlineStatus.textContent='Offline sync failed: '+error.message;}
    finally{if(current()){offlineBusy=false;offlineEnableButton.disabled=false;offlineSyncButton.disabled=false;}}
  }
  offlineEnableButton.addEventListener('click',()=>{void syncOfflineLibrary(true);});
  offlineSyncButton.addEventListener('click',()=>{void syncOfflineLibrary(false);});
  document.getElementById('offline-free-button').addEventListener('click',async()=>{if(!offlineLibrary)return;try {await offlineLibrary.freeOlderReadUnstarred(new Date(Date.now()-30*86400000).toISOString());await updateOfflineStatus();}catch(error){offlineStatus.textContent=error.message;}});
  document.getElementById('offline-clear-button').addEventListener('click',async()=>{if(!offlineLibrary||!document.getElementById('offline-clear-confirm').checked)return;try {await offlineLibrary.clearCache();await updateOfflineStatus();}catch(error){offlineStatus.textContent=error.message;}});
  function renderOfflineBanner(){const banner=document.getElementById('offline-mode-banner');banner.classList.toggle('hidden',!isOfflineReading()&&!offlineQueuedCount);banner.textContent=(isOfflineReading()?'Offline · saved articles only. ':'')+(offlineQueuedCount?offlineQueuedCount+' changes pending sync.':'');}
  function mountNotifications(){if(notificationPanel){void notificationPanel.refresh();return;}if(window.PigeonNotifications)notificationPanel=window.PigeonNotifications.mount({container:document.getElementById('notifications-content'),authenticatedJson:onlineAuthenticatedJson,authenticatedFetch,getSubscriptions:getFeedSubscriptions,getSessionIdentity:()=>({token:session.token,accountHash:session.accountHash,generation:accountGeneration})});}
  function prepareNotificationAction() {
    if(!window.location?.href||pendingNotificationAction)return;
    const params=new URL(window.location.href).searchParams;const id=params.get('article'),action=params.get('notificationAction');
    if(!id||!/^[1-9][0-9]*$/.test(id))return;
    if(action&&!['read','star'].includes(action))return;
    pendingNotificationAction={itemId:id,action,generation:accountGeneration,token:session.token};
    const panel=document.getElementById('notification-action-panel');panel.classList.remove('hidden');
    document.getElementById('notification-action-text').textContent=action==='read'?'This notification asks to mark its story read. Confirm to save that change.':action==='star'?'This notification asks to star its story. Confirm to save that change.':'Open the story from this notification.';
    document.getElementById('notification-confirm-button').textContent=action?'Confirm article action':'Open story';
  }
  document.getElementById('notification-cancel-button').addEventListener('click',()=>{pendingNotificationAction=null;document.getElementById('notification-action-panel').classList.add('hidden');if(window.history?.replaceState){const url=new URL(window.location.href);url.searchParams.delete('notificationAction');window.history.replaceState(null,'',url);}});
  document.getElementById('notification-confirm-button').addEventListener('click',async()=>{
    const request=pendingNotificationAction,button=document.getElementById('notification-confirm-button');if(!request||button.disabled||pendingArticleMutation)return;
    button.disabled=true;
    try {await ensureArticleContent([request.itemId],request);if(pendingNotificationAction!==request||!requestBelongsToCurrentSession(request.generation,request.token))return;
      selectedItemId=request.itemId;noteCardsStoryOpened(request.itemId);heldReaderArticle={itemId:request.itemId,viewId:activeViewId,queryKey:getViewQueryKey(activeViewId)};
      // In Cards the story opens over the page (and leaves Home), so it is on screen when logged.
      if(isCardsLook()){if(cardsHomeShown){cardsHomeShown=false;renderFeeds();renderArticles();}setMobilePane('reader',true);}
      // Confirming an action shows the story too; that counts as opening it only once it is read.
      noteArticleOpened(request.itemId,Boolean(request.action));renderReader();
      if(request.action)await mutateArticleState(request.itemId,request.action==='read'?'read':'starred',true);
      if(!requestBelongsToCurrentSession(request.generation,request.token))return;
      if(request.action&&!getArticleState(loadedItemsById[request.itemId],request.action==='read'?'read':'starred'))throw new Error('Article action was not confirmed. Retry.');
      pendingNotificationAction=null;document.getElementById('notification-action-panel').classList.add('hidden');
      if(window.history?.replaceState){const url=new URL(window.location.href);url.searchParams.delete('notificationAction');window.history.replaceState(null,'',url);}
    }catch(error){if(pendingNotificationAction===request)document.getElementById('notification-action-text').textContent='Could not complete this notification action. Retry after reconnecting.';}
    finally{if(requestBelongsToCurrentSession(request.generation,request.token))button.disabled=false;}
  });

  function requestBelongsToCurrentSession(generation, token) {
    return generation === accountGeneration && token === session.token && session.status === 'authenticated';
  }

  function refreshInFlightContentIds() {
    inFlightContentIds = [...inFlightContentRequests.keys()];
  }

  function startContentRequest(itemIdsForRequest, generation, token) {
    const uniqueItemIds = [...new Set(itemIdsForRequest)].filter(Boolean);
    if (uniqueItemIds.length === 0) {
      return Promise.resolve([]);
    }

    let resolveRequest;
    let rejectRequest;
    const requestPromise = new Promise((resolve, reject) => {
      resolveRequest = resolve;
      rejectRequest = reject;
    });
    const job = {
      itemIds: uniqueItemIds,
      generation,
      token,
      stateMutationId: articleStateMutationId,
      promise: requestPromise,
      resolve: resolveRequest,
      reject: rejectRequest,
      counted: false,
      controller: new AbortController(),
    };

    for (const itemId of uniqueItemIds) {
      inFlightContentRequests.set(itemId, requestPromise);
    }
    contentRequestQueue.push(job);
    refreshInFlightContentIds();
    pumpContentRequests();
    return requestPromise;
  }

  function finishContentRequestJob(job) {
    if (job.counted) {
      job.counted = false;
      activeContentRequestCount -= 1;
      activeContentRequestJobs.delete(job);
    }
    for (const itemId of job.itemIds) {
      if (inFlightContentRequests.get(itemId) === job.promise) {
        inFlightContentRequests.delete(itemId);
      }
    }
    refreshInFlightContentIds();
    pumpContentRequests();
    if (session.status === 'authenticated') {
      loadMoreButton.disabled = inFlightContentIds.length > 0 || isLoadingItemIdsPage;
      renderArticleWindowControls();
      if (inFlightContentIds.length === 0 && !isLoadingItemIdsPage) keyboardRevealSelection = null;
    }
  }

  function pumpContentRequests() {
    while (activeContentRequestCount < CONTENT_REQUEST_CONCURRENCY && contentRequestQueue.length > 0) {
      const job = contentRequestQueue.shift();
      job.counted = true;
      activeContentRequestCount += 1;
      activeContentRequestJobs.add(job);

      if (!requestBelongsToCurrentSession(job.generation, job.token)) {
        job.resolve([]);
        finishContentRequestJob(job);
        continue;
      }

      const form = new FormData();
      for (const itemId of job.itemIds) {
        form.append('i', itemId);
      }

      Promise.resolve()
        .then(() =>
          authenticatedJson('/reader/api/0/stream/items/contents', {
            method: 'POST',
            body: form,
            signal: job.controller.signal,
          }),
        )
        .then((payload) => {
          if (!requestBelongsToCurrentSession(job.generation, job.token)) {
            return [];
          }

          if (!payload || !Array.isArray(payload.items)) {
            throw new Error('Invalid article content response');
          }
          const returnedItems = payload.items;
          const returnedIds = new Set(
            returnedItems
              .map((item) => (item && item.id ? client.normalizeBrowserItemId(String(item.id)) : ''))
              .filter(Boolean),
          );
          const missingIds = job.itemIds
            .map((itemId) => client.normalizeBrowserItemId(String(itemId)))
            .filter((itemId) => !returnedIds.has(itemId));
          if (missingIds.length > 0) {
            throw new Error('Incomplete article content response');
          }
          if(offlineLibrary && !isOfflineReading()) void offlineLibrary.storeBodies(returnedItems).catch(()=>{});
          const mergedIds = [];
          for (const item of returnedItems) {
            const mergedId = mergeArticleIntoCache(item, job.generation, job.stateMutationId);
            if (mergedId) mergedIds.push(mergedId);
          }
          markContentLoaded(mergedIds);
          if (activeViewRequestId > 0 && requestBelongsToCurrentSession(job.generation, job.token)) {
            renderArticles();
            renderReader();
          }
          return returnedItems;
        })
        .then(
          (returnedItems) => {
            finishContentRequestJob(job);
            job.resolve(returnedItems);
          },
          (error) => {
            finishContentRequestJob(job);
            job.reject(error);
          },
        );
    }
  }

  async function ensureArticleContent(itemIdsToLoad, options) {
    const generation = options?.generation ?? accountGeneration;
    const token = options?.token ?? session.token;
    if (!requestBelongsToCurrentSession(generation, token)) {
      return;
    }

    const uniqueItemIds = [...new Set(itemIdsToLoad)].filter(Boolean);
    const pendingRequests = new Map();
    const newItemIds = [];
    for (const itemId of uniqueItemIds) {
      const existingRequest = inFlightContentRequests.get(itemId);
      if (!existingRequest && !options?.refresh && articleCache.has(itemId)) {
        continue;
      }
      if (existingRequest) {
        const requestItemIds = pendingRequests.get(existingRequest) || [];
        requestItemIds.push(itemId);
        pendingRequests.set(existingRequest, requestItemIds);
      } else {
        newItemIds.push(itemId);
      }
    }

    const batches = [];
    for (let index = 0; index < newItemIds.length; index += client.CONTENT_CHUNK_SIZE) {
      batches.push(newItemIds.slice(index, index + client.CONTENT_CHUNK_SIZE));
    }

    let nextBatchIndex = 0;
    const workers = Array.from(
      { length: Math.min(CONTENT_REQUEST_CONCURRENCY, batches.length) },
      async () => {
        let returnedItemCount = 0;
        while (nextBatchIndex < batches.length) {
          const batch = batches[nextBatchIndex];
          nextBatchIndex += 1;
          const returnedItems = await startContentRequest(batch, generation, token);
          returnedItemCount += Array.isArray(returnedItems) ? returnedItems.length : 0;
        }
        return returnedItemCount;
      },
    );

    const existingEntries = [...pendingRequests.entries()];
    const results = await Promise.allSettled([
      ...existingEntries.map(([request]) => request),
      ...workers,
    ]);
    let returnedItemCount = 0;
    const retryItemIds = [];
    for (let index = 0; index < existingEntries.length; index += 1) {
      const result = results[index];
      const requestItemIds = existingEntries[index][1];
      if (result.status === 'fulfilled') {
        returnedItemCount += Array.isArray(result.value) ? result.value.length : 0;
      }
      if (result.status === 'rejected') {
        retryItemIds.push(...requestItemIds);
      } else if (requestItemIds.some((itemId) => !articleCache.has(itemId))) {
        retryItemIds.push(...requestItemIds.filter((itemId) => !articleCache.has(itemId)));
      }
    }

    const workerResults = results.slice(existingEntries.length);
    const failedWorker = workerResults.find((result) => result.status === 'rejected');
    if (failedWorker) {
      throw failedWorker.reason;
    }
    returnedItemCount += workerResults.reduce(
      (count, result) => count + (result.status === 'fulfilled' ? Number(result.value) || 0 : 0),
      0,
    );

    if (
      retryItemIds.length > 0 &&
      options?.retryFailedShared !== false &&
      requestBelongsToCurrentSession(generation, token)
    ) {
      returnedItemCount += await ensureArticleContent(
        [...new Set(retryItemIds)],
        { ...options, generation, token, retryFailedShared: false },
      );
    }

    return returnedItemCount;
  }

  function addClassNames(element, classNames) {
    for (const className of classNames) {
      if (className) {
        element.classList.add(className);
      }
    }
  }

  function clearElement(element) {
    element.replaceChildren();
  }

  function createNode(tagName, options) {
    const element = document.createElement(tagName);
    if (options && options.classNames) {
      addClassNames(element, options.classNames);
    }
    if (options && Object.prototype.hasOwnProperty.call(options, 'text')) {
      element.textContent = options.text;
    }
    if (options && options.attributes) {
      for (const [name, value] of Object.entries(options.attributes)) {
        element.setAttribute(name, String(value));
      }
    }
    return element;
  }

  function formatTimestamp(timestampSeconds) {
    if (!timestampSeconds) {
      return '';
    }

    const date = new Date(timestampSeconds * 1000);
    const options = { weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' };
    if (date.getFullYear() !== new Date().getFullYear()) options.year = 'numeric';
    return date.toLocaleString(undefined, options);
  }

  function getActiveView() {
    return views.find((view) => view.id === activeViewId) || views[0] || null;
  }

  function getFolderViews() {
    return views.filter((view) => view.kind === 'folder');
  }

  function getFeedViews() {
    return views.filter((view) => view.kind === 'feed');
  }

  function getChildFeedViews(folderId) {
    return getFeedViews().filter((view) => view.parentId === folderId);
  }

  function isUnreadFilterActive() {
    return sidebarFilter === 'unread';
  }

  function isTodayView() {
    const activeView = getActiveView();
    return activeView && activeView.kind === 'today';
  }

  // Today or Last 7 Days: lists bounded by local days.
  function isTimeWindowView() {
    return client.isTimeWindowView(getActiveView());
  }

  function isSavedView() {
    return getActiveView()?.kind === 'saved';
  }

  // Saved items live in the Read It Later feed; extractionState is only ever set on them.
  let savedFeedLookup = { views: null, feedStreamId: undefined };
  function isSavedItem(item) {
    if (!item) return false;
    if (savedFeedLookup.views !== views) savedFeedLookup = { views, feedStreamId: views.find((view) => view.kind === 'saved')?.feedStreamId };
    const feedStreamId = savedFeedLookup.feedStreamId;
    return Boolean((feedStreamId && item.origin?.streamId === feedStreamId) || typeof item.extractionState === 'string');
  }

  function isVideoItem(item) {
    return item?.mediaKind === 'video' || Boolean(client.extractYouTubeVideoId(item?.alternate?.[0]?.href));
  }

  // Last 7 Days keeps the window it was loaded with until it reloads, so the
  // list keeps matching its own query across local midnight.
  function getActiveWindowBounds() {
    const view = getActiveView();
    return (view?.kind === 'last-7-days' && viewDayBounds.get(view.id)) || client.getViewDayBounds(view);
  }

  function getTimeWindowCandidateIds() {
    const state = getViewState(activeViewId);
    const bounds = getActiveWindowBounds();
    const day = bounds.startSeconds + ':' + bounds.endSeconds;
    if (state.windowDay !== day) {
      state.windowDay = day;
      state.windowStart = 0;
      state.windowAnchorId = null;
    }
    // Only a number is retained per membership ID. Evictable titles and bodies
    // must not decide whether a previously verified story still belongs to the window.
    return itemIds.filter((id) => {
      const published = loadedItemsById[id]?.published ?? state.publicationDates.get(id);
      if (typeof published !== 'number' || !Number.isFinite(published)) return true;
      state.publicationDates.set(id, published);
      return published >= bounds.startSeconds && published < bounds.endSeconds;
    });
  }

  function isClientLengthFilterActive(view = getActiveView()) {
    return Boolean(view && view.kind !== 'saved' && view.kind !== 'recommended' && articleLengthFilter !== 'any');
  }

  function getUnfilteredWindowCandidateIds() {
    return isTimeWindowView() ? getTimeWindowCandidateIds() : itemIds;
  }

  function getWindowCandidateIds() {
    reconcileArticleQueryBoundary();
    const base = getUnfilteredWindowCandidateIds();
    if (!isClientLengthFilterActive()) return base;
    return base.filter((id) => {
      const item = loadedItemsById[id];
      return Boolean(item) && client.matchesArticleTimeBox(item, articleKindFilter, articleLengthFilter);
    });
  }

  function reconcileArticleQueryBoundary() {
    if (!getActiveView() || !activeLoadedQueryKey || activeLoadedQueryKey === getViewQueryKey(activeViewId)) return;
    activeLoadedQueryKey = getViewQueryKey(activeViewId);
    clearKeptItemIds();
    const state = getViewState(activeViewId);
    activeViewRequestId += 1;
    itemIds = [...state.itemIds];
    nextItemIdsContinuation = state.continuation;
    selectedItemId = state.selectedItemId;
    heldReaderArticle = null;
    activeItemIdsPageRequest = null;
    isLoadingItemIdsPage = false;
    if (window.navigator?.onLine === false) return;
    const owner = { queryKey: activeLoadedQueryKey, generation: accountGeneration, token: session.token };
    queuedQueryReload = owner;
    Promise.resolve().then(() => {
      if (queuedQueryReload !== owner) return;
      queuedQueryReload = null;
      if (owner.queryKey === getViewQueryKey(activeViewId) && requestBelongsToCurrentSession(owner.generation, owner.token)) {
        void loadActiveView();
      }
    });
  }

  function reconcileWindowMembershipBoundary() {
    if (!isTimeWindowView() || isLoadingItemIdsPage || !hasReachedWindowBoundary()) return;
    const state = getViewState(activeViewId);
    const kept = getKeptItemIds(state);
    if (!nextItemIdsContinuation && itemIds.every((id) => state.confirmedItemIds.has(id) || kept?.has(id))) return;
    // The ordered current root has reached the day before the window, so all of its IDs
    // are confirmed even when the server still has older pages. Cached tails
    // must no longer retain removed stories or their previous ordering.
    itemIds = withKeptItemIds(state, [...state.confirmedItemIds], '');
    state.itemIds = [...itemIds];
    state.continuation = '';
    nextItemIdsContinuation = '';
    const membership = new Set(itemIds);
    for (const id of state.publicationDates.keys()) {
      if (!membership.has(id)) state.publicationDates.delete(id);
    }
    if (selectedItemId && !membership.has(selectedItemId)) selectedItemId = null;
    state.selectedItemId = selectedItemId;
  }

  function getVisibleItemIds() {
    reconcileWindowMembershipBoundary();
    const state = getViewState(activeViewId);
    const candidates = getWindowCandidateIds();
    const anchoredIndex = state.windowAnchorId ? candidates.indexOf(state.windowAnchorId) : -1;
    if (anchoredIndex >= 0 && state.windowStart > 0) state.windowStart = anchoredIndex;
    else if (!nextItemIdsContinuation || state.windowStart < candidates.length) {
      const lastWindow = Math.floor(Math.max(0, candidates.length - 1) / ARTICLE_WINDOW_SIZE) * ARTICLE_WINDOW_SIZE;
      state.windowStart = Math.min(Math.floor(state.windowStart / ARTICLE_WINDOW_SIZE) * ARTICLE_WINDOW_SIZE, lastWindow);
    }
    const visible = candidates.slice(state.windowStart, state.windowStart + ARTICLE_WINDOW_SIZE);
    state.windowAnchorId = visible[0] || null;
    return visible;
  }

  function hasReachedWindowBoundary() {
    if (!isTimeWindowView()) return false;
    const state = getViewState(activeViewId);
    const bounds = getActiveWindowBounds();
    return itemIds.some((id) => {
      const published = loadedItemsById[id]?.published ?? state.publicationDates.get(id);
      return state.confirmedItemIds.has(id) && typeof published === 'number' && published < bounds.startSeconds;
    });
  }

  function renderArticleWindowControls() {
    const active = Boolean(getActiveView());
    const state = active ? getViewState(activeViewId) : null;
    const candidates = active ? getWindowCandidateIds() : [];
    const busy = inFlightContentIds.length > 0 || isLoadingItemIdsPage;
    const more = active && (state.windowStart + ARTICLE_WINDOW_SIZE < candidates.length ||
      (!hasReachedWindowBoundary() && Boolean(nextItemIdsContinuation)));
    articleWindowControls.classList.toggle('hidden', !active || (state.windowStart === 0 && !more));
    articleNewerButton.disabled = busy || !active || state.windowStart === 0;
    articleOlderButton.disabled = busy || !more;
  }

  function moveArticleWindow(direction, keyboard = false) {
    if (!getActiveView() || inFlightContentIds.length > 0 || isLoadingItemIdsPage) return false;
    getVisibleItemIds();
    const state = getViewState(activeViewId);
    const candidates = getWindowCandidateIds();
    const start = Math.max(0, state.windowStart + direction * ARTICLE_WINDOW_SIZE);
    if (start === state.windowStart ||
        (direction > 0 && start >= candidates.length && (hasReachedWindowBoundary() || !nextItemIdsContinuation))) return false;
    state.windowNavigation = true;
    state.lengthAutoPages = 0;
    state.windowStart = start;
    state.windowAnchorId = candidates[start] || null;
    const visible = getNavigableItemIds();
    const nextItemId = direction < 0 && keyboard ? visible[visible.length - 1] || null : visible[0] || null;
    notePassedOverStory(nextItemId);
    selectedItemId = nextItemId;
    state.selectedItemId = selectedItemId;
    // Stepping past the end of a window is still the reader choosing the next
    // article. When that window is not loaded yet, the list picks its first
    // article once it arrives (renderArticles), and that pick is the open.
    if (keyboard && selectedItemId) {
      noteArticleOpened(selectedItemId, true);
      noteCardsStoryOpened(selectedItemId);
    } else pendingKeyboardWindowStep = keyboard ? { viewId: activeViewId, windowStart: start } : null;
    keyboardRevealSelection = keyboard && selectedItemId ? { itemId: selectedItemId, viewId: activeViewId, generation: accountGeneration } : null;
    restoreArticleScrollTop(0);
    renderArticles();
    renderReader();
    saveActiveViewState();
    if (offlineLibrary || !window.navigator || window.navigator.onLine !== false) void continueLoadingWindow(activeViewRequestId);
    if (inFlightContentIds.length === 0 && !isLoadingItemIdsPage && !shouldContinueLoadingWindow()) keyboardRevealSelection = null;
    return true;
  }

  function shouldShowFeedInSidebar(view) {
    return !isUnreadFilterActive() || view.unreadCount > 0;
  }

  function getVisibleFolderViews() {
    const unreadOnly = isUnreadFilterActive();
    return getFolderViews().filter((view) => !unreadOnly || view.unreadCount > 0);
  }

  function getVisibleChildFeedViews(folderId) {
    return getChildFeedViews(folderId).filter(shouldShowFeedInSidebar);
  }

  function getParentFolderView(view) {
    const parentId = view && view.parentId;
    if (!parentId) {
      return null;
    }

    return views.find((candidate) => candidate.id === parentId) || null;
  }

  function pruneExpandedFolders() {
    const activeFolderIds = new Set(getFolderViews().map((view) => view.id));
    expandedFolderIds = new Set([...expandedFolderIds].filter((folderId) => activeFolderIds.has(folderId)));
  }

  function formatUnreadCount(unreadCount) {
    return unreadCount >= 0 ? String(unreadCount) : '';
  }

  function renderMarkAllAsReadAction() {
    if (!markAllAsReadButton) {
      return;
    }

    const activeView = getActiveView();
    // Archiving a whole reading list at once is not a Read It Later action.
    if (!activeView || activeView.kind === 'saved' || editorial.isView(activeView.id)) {
      markAllAsReadButton.classList.add('hidden');
      markAllAsReadButton.disabled = true;
      markAllAsReadButton.setAttribute('aria-disabled', 'true');
      markAllAsReadButton.textContent = 'Mark all as read';
      return;
    }

    const hasUnreadItems = ['today', 'last-7-days', 'starred', 'recommended'].includes(activeView.kind) ? itemIds.length > 0 : activeView.unreadCount > 0;
    const isDisabled = Boolean(pendingArticleMutation) || !hasUnreadItems || isOfflineReading() || isClientLengthFilterActive(activeView);
    const scopeLabel = 'Mark all items in ' + activeView.title + ' as read';
    markAllAsReadButton.classList.remove('hidden');
    markAllAsReadButton.disabled = isDisabled;
    markAllAsReadButton.setAttribute('aria-disabled', isDisabled ? 'true' : 'false');
    markAllAsReadButton.setAttribute('aria-label', scopeLabel);
    markAllAsReadButton.textContent = pendingArticleMutation?.kind === 'bulk' && pendingArticleMutation.scope === 'all'
      ? 'Marking all as read…' : 'Mark all as read';
  }
  function isReaderVisible() {
    return session.status === 'authenticated' && !readerShell.classList.contains('hidden');
  }

  function restoreReaderKeyboardFocus() {
    if (!isReaderVisible() || typeof readerShell.focus !== 'function') {
      return;
    }

    readerShell.focus({ preventScroll: true });
  }

  function getNavigationDirectionFromKeyEvent(event) {
    const key = typeof event.key === 'string' ? event.key.toLowerCase() : '';
    const shortcuts = readingPreferences?.shortcuts || {next:'j',previous:'k',read:'m',star:'s'};
    if (key !== 'j' && key !== 'k') {
      return 0;
    }

    if (event.metaKey || event.ctrlKey || event.altKey) {
      return 0;
    }

    return key === 'j' ? 1 : -1;
  }

  function isEditableTarget(target) {
    let current = target;
    while (current) {
      const tagName = typeof current.tagName === 'string' ? current.tagName.toLowerCase() : '';
      if (tagName === 'input' || tagName === 'textarea' || tagName === 'select') {
        return true;
      }

      if (current.isContentEditable) {
        return true;
      }

      if (typeof current.getAttribute === 'function') {
        const contentEditable = current.getAttribute('contenteditable');
        if (contentEditable && contentEditable.toLowerCase() !== 'false') {
          return true;
        }
      }

      current = current.parentElement || null;
    }

    return false;
  }

  // The order j and k walk: the list as shown, each story once. In a folder
  // that is the first appearance of each story across its sections.
  function getNavigableItemIds() {
    return getSectionLayout()?.order || getFrontPageLayout()?.order || getVisibleItemIds();
  }

  async function loadAdjacentKeyboardArticle() {
    const owner = { generation: accountGeneration, token: session.token, requestId: activeViewRequestId,
      viewId: activeViewId, itemId: selectedItemId, epoch: getViewState(activeViewId).membershipEpoch };
    await loadNextItemIdsPage(owner.requestId);
    if (!requestBelongsToCurrentSession(owner.generation, owner.token) || owner.requestId !== activeViewRequestId ||
        owner.viewId !== activeViewId || owner.itemId !== selectedItemId ||
        owner.epoch !== getViewState(activeViewId).membershipEpoch) return;
    const visible = getNavigableItemIds();
    const index = visible.indexOf(owner.itemId);
    const adjacentId = index >= 0 ? visible[index + 1] : null;
    // A failed page/body remains explicitly retryable without immediately
    // issuing a second request or moving away from the current reader.
    if (adjacentId && articleCache.has(adjacentId)) await selectArticle(adjacentId, { keyboard: true });
  }

  function moveArticleSelection(direction) {
    if (!isReaderVisible()) {
      return false;
    }

    if (isTimeWindowView()) {
      renderArticles();
      renderReader();
    }
    if (editorial.isView(activeViewId)) return editorial.move(selectedItemId, direction);
    const navigableIds = getNavigableItemIds();
    // In Cards nothing is chosen until a story is opened: the first step goes to
    // the first story drawn (a Front Page's lead), not past the one picked on arrival.
    if (isCardsLook() && !isSavedView() && navigableIds.length > 0 && !isCardsStoryOpenedHere(selectedItemId)) {
      void selectArticle(navigableIds[0], { keyboard: true });
      return true;
    }
    const selectedIndex = selectedItemId ? navigableIds.indexOf(selectedItemId) : -1;
    if (selectedIndex === -1) {
      if (hasHeldReaderSelection()) {
        const itemId = direction > 0 ? navigableIds[0] : navigableIds[navigableIds.length - 1];
        if (itemId) { void selectArticle(itemId, { keyboard: true }); return true; }
      }
      return false;
    }

    const nextIndex = selectedIndex + direction;
    if (nextIndex < 0 || nextIndex >= navigableIds.length) {
      if (direction > 0 && getVisibleItemIds().length < ARTICLE_WINDOW_SIZE && nextItemIdsContinuation && !hasReachedWindowBoundary()) {
        if (inFlightContentIds.length > 0 || isLoadingItemIdsPage || (window.navigator?.onLine === false && !offlineLibrary)) return false;
        void loadAdjacentKeyboardArticle();
        return true;
      }
      return moveArticleWindow(direction, true);
    }

    void selectArticle(navigableIds[nextIndex], { keyboard: true });
    return true;
  }

  function handleArticleNavigationKeydown(event) {
    readingMeter.interact(Date.now());
    if (!libraryPanel.classList.contains('hidden') || !settingsPanel.classList.contains('hidden')) return false;
    // Escape closes the image zoom first, then a story open over the cards.
    if (event.key === 'Escape' && !zoomPanel.classList.contains('hidden')) {
      if (typeof event.preventDefault === 'function') event.preventDefault();
      closeImageZoom();
      return true;
    }
    if (event.key === 'Escape' && isCardsStoryOpen() && isReaderVisible() && !isEditableTarget(event.target)) {
      if (typeof event.preventDefault === 'function') event.preventDefault();
      returnToCards();
      return true;
    }
    // Home has no stories to step through.
    if (isCardsLook() && cardsHomeShown) return false;
    const key = typeof event.key === 'string' ? event.key.toLowerCase() : '';
    const shortcuts = readingPreferences?.shortcuts || {next:'j',previous:'k',read:'m',star:'s'};
    if ((key === shortcuts.read || key === shortcuts.star) && !event.metaKey && !event.ctrlKey && !event.altKey &&
        isReaderVisible() && !isEditableTarget(event.target) && !pendingArticleMutation &&
        articleCache.has(selectedItemId)) {
      if (typeof event.preventDefault === 'function') event.preventDefault();
      void toggleSelectedArticleState(key === shortcuts.read ? 'read' : 'starred');
      return true;
    }
    const direction = !event.metaKey && !event.ctrlKey && !event.altKey && key === shortcuts.next ? 1 : !event.metaKey && !event.ctrlKey && !event.altKey && key === shortcuts.previous ? -1 : getNavigationDirectionFromKeyEvent({...event,key:['j','k'].includes(key)?'':event.key});
    if (!direction) {
      return false;
    }

    if (!isReaderVisible() || isEditableTarget(event.target)) {
      return false;
    }

    const moved = moveArticleSelection(direction);
    if (moved && typeof event.preventDefault === 'function') {
      event.preventDefault();
    }

    return moved;
  }

  function detachFrameNavigationListener() {
    if (!activeFrameDocument || typeof activeFrameDocument.removeEventListener !== 'function') {
      activeFrameDocument = null;
      return;
    }

    activeFrameDocument.removeEventListener('keydown', handleArticleNavigationKeydown);
    activeFrameDocument.removeEventListener('scroll', handleReaderProgress);
    activeFrameDocument.removeEventListener('click', handleFrameLinkClick);
    activeFrameDocument.removeEventListener('auxclick', handleFrameLinkClick);
    activeFrameDocument.removeEventListener('click', zoomReadingImage);
    activeFrameDocument.removeEventListener('click', client.followInPageLink);
    activeFrameDocument.removeEventListener('contextmenu', handleFrameContextMenu);
    activeFrameDocument.removeEventListener('pointerdown', handleFramePointerDown);
    activeFrameDocument = null;
  }

  // The parent document never sees pointer events inside the frame.
  function handleFramePointerDown(event) {
    readingMeter.interact(Date.now());
    if (event?.button !== 2) closeLinkContextMenu(false);
  }

  function attachFrameNavigationListener() {
    const frameDocument = readerFrame.contentDocument;
    if (!frameDocument || typeof frameDocument.addEventListener !== 'function') {
      return;
    }

    if (frameDocument === activeFrameDocument) {
      if (typeof frameDocument.removeEventListener === 'function') {
        frameDocument.removeEventListener('keydown', handleArticleNavigationKeydown);
      }
    } else {
      detachFrameNavigationListener();
    }
    frameDocument.addEventListener('keydown', handleArticleNavigationKeydown);
    frameDocument.addEventListener('scroll', handleReaderProgress);
    frameDocument.addEventListener('click', handleFrameLinkClick);
    frameDocument.addEventListener('auxclick', handleFrameLinkClick);
    frameDocument.addEventListener('click', zoomReadingImage);
    frameDocument.addEventListener('click', client.followInPageLink);
    frameDocument.addEventListener('contextmenu', handleFrameContextMenu);
    frameDocument.addEventListener('pointerdown', handleFramePointerDown);
    activeFrameDocument = frameDocument;
  }

  function createPendingContentPlan(preferredItemId) {
    const loadedIds = articleCache;
    const activeState = getViewState(activeViewId, false);
    const knownContentIds = activeState?.contentLoadedIds || new Set();
    const memberIds = new Set(itemIds);
    const plannedIdSet = new Set();
    const plannedIds = [];
    const targetItemId = preferredItemId || selectedItemId;

    // A provisional cached tail must not block pagination on a deleted body.
    // Its missing content becomes loadable once a current page confirms it.
    const addId = (itemId, force = false) => {
      if (
        !itemId ||
        loadedIds.has(itemId) ||
        (!force && knownContentIds.has(itemId)) ||
        plannedIdSet.has(itemId) ||
        (activeState?.hasMembership && !activeState.confirmedItemIds.has(itemId)) ||
        !memberIds.has(itemId)
      ) {
        return;
      }
      plannedIdSet.add(itemId);
      plannedIds.push(itemId);
    };

    // A selected article cache miss remains loadable after finding the day before the window.
    addId(targetItemId, true);
    const windowStartSeconds = isTimeWindowView() ? getActiveWindowBounds().startSeconds : null;
    const scanIds = isClientLengthFilterActive() ? getUnfilteredWindowCandidateIds() : getVisibleItemIds();
    for (const itemId of scanIds) {
      // Finish loading unknown articles before the first known older article.
      const published = loadedItemsById[itemId]?.published;
      if (windowStartSeconds !== null && typeof published === 'number' && published < windowStartSeconds) {
        break;
      }
      addId(itemId, !loadedItemsById[itemId]);
      if (plannedIds.length >= client.CONTENT_CHUNK_SIZE) {
        break;
      }
    }

    return plannedIds;
  }

  function resetReaderState() {
    flushReadingLog();
    readingMeter.close();
    pendingKeyboardOpen = null;
    pendingKeyboardWindowStep = null;
    impressionSession = null;
    cancelViewLoads();
    cancelContentLoads();
    itemIds = [];
    nextItemIdsContinuation = '';
    isLoadingItemIdsPage = false;
    loadedItemsById = {};
    selectedItemId = null;
    clearElement(articlesList);
    loadMoreButton.disabled = false;
    loadMoreButton.classList.add('hidden');
    renderArticles();
    renderReader();
  }

  function setLoggedOut(message, keepStoredToken) {
    flushReadingLog();
    activeLoginAttemptId += 1;
    setMobilePane('stream');
    // Cards starts on Home after the next sign-in, as on a page load.
    cardsHomeShown = isCardsLook();
    setSearchOpen(false);
    clearAccountCache();
    session = client.applyUnauthorizedState(session);
    if (!keepStoredToken) clearStoredToken();
    cancelPendingValidation();
    resetReaderState();
    detachFrameNavigationListener();
    cancelStatusLoads();
    views = [];
    expandedFolderIds = new Set();
    clearElement(viewsList);
    clearElement(foldersList);
    clearElement(feedsList);
    if (sidebarFilterEmpty) sidebarFilterEmpty.classList.add('hidden');
    foldersStatus.textContent = 'Tagged feeds appear here.';
    feedsStatus.textContent = 'Uncategorized feeds appear here after login.';
    sidebarCurrentTitle.textContent = 'All items';
    sidebarCurrentMeta.textContent = 'Choose a stream to load article previews.';
    articlesHeading.textContent = 'All items';
    settingsPanel.classList.add('hidden');
    settingsContent.textContent = 'Open settings to load status.';
    statusLoaded = false;
    loginScreen.classList.remove('hidden');
    readerShell.classList.add('hidden');
    loginError.textContent = message || '';
  }

  function setLoggedIn() {
    loginError.textContent = '';
    loginScreen.classList.add('hidden');
    readerShell.classList.remove('hidden');
    applyStoredColumnWidths();
    restoreReaderKeyboardFocus();
  }

  async function validateToken(token) {
    const response = await fetch('/app/session', {
      headers: {
        Authorization: 'GoogleLogin auth=pigeon/' + token,
      },
    });

    if (response.status === 204) return true;
    // A server error says nothing about the token: fail like an unreachable server and keep it.
    // Any other answer (401, or a 403/404 from something in front of the Worker) rejects it.
    if (response.status >= 500) throw new Error('Session check failed: ' + response.status);
    return false;
  }

  function createViewButton(view, extraClassNames) {
    const button = createNode('button', {
      classNames: ['list-button', view.id === activeViewId && !(isCardsLook() && cardsHomeShown) ? 'is-active' : ''].concat(extraClassNames || []),
      attributes: {
        type: 'button',
        'data-view-id': view.id,
        'data-view-kind': view.kind || '',
      },
    });
    button.addEventListener('click', () => {
      setMobilePane('stream', true);
      void selectView(view.id);
    });

    const row = createNode('span', { classNames: ['feed-row'] });
    const titleGroup = createNode('span', { classNames: ['feed-title-line'] });
    if (view.iconUrl) {
      const icon = createNode('img', {
        classNames: ['feed-icon'],
        attributes: {
          src: view.iconUrl,
          alt: '',
          width: '16',
          height: '16',
        },
      });
      titleGroup.appendChild(icon);
    }
    titleGroup.appendChild(createNode('span', { classNames: ['feed-title'], text: view.title }));
    row.appendChild(titleGroup);
    row.appendChild(createNode('span', { classNames: ['feed-count'], text: ['recent', 'starred'].includes(view.kind) ? '' : formatUnreadCount(view.unreadCount) }));
    button.appendChild(row);

    if (view.kind === 'folder') {
      const childViews = isUnreadFilterActive() ? getVisibleChildFeedViews(view.id) : getChildFeedViews(view.id);
      button.appendChild(
        createNode('span', {
          classNames: ['feed-meta'],
          text: childViews.length + ' feed' + (childViews.length === 1 ? '' : 's'),
        }),
      );
    }

    return button;
  }

  function createFolderToggleButton(folderView) {
    const isExpanded = expandedFolderIds.has(folderView.id);
    const button = createNode('button', {
      classNames: ['folder-toggle'],
      attributes: {
        type: 'button',
        'aria-expanded': isExpanded ? 'true' : 'false',
        'aria-label': (isExpanded ? 'Collapse ' : 'Expand ') + folderView.title,
        'data-folder-toggle-id': folderView.id,
      },
    });
    button.appendChild(createNode('span', { classNames: ['feed-disclosure'], attributes: { 'aria-hidden': 'true' } }));
    button.addEventListener('click', () => {
      const nextExpanded = !expandedFolderIds.has(folderView.id);
      if (nextExpanded) {
        expandedFolderIds.add(folderView.id);
        renderFeeds();
        return;
      }

      expandedFolderIds.delete(folderView.id);
      const activeView = getActiveView();
      if (activeView && activeView.parentId === folderView.id) {
        void selectView(folderView.id);
        return;
      }
      renderFeeds();
    });
    return button;
  }

  function renderViewList(targetList, availableViews, options) {
    clearElement(targetList);

    for (const view of availableViews) {
      const listItem = createNode('li');
      listItem.appendChild(createViewButton(view, options && options.child ? ['is-child'] : []));
      targetList.appendChild(listItem);
    }
  }

  function renderFolderList(targetList, folderViews) {
    clearElement(targetList);

    for (const folderView of folderViews) {
      const folderItem = createNode('li', { classNames: ['folder-list-item'] });
      folderItem.appendChild(createFolderToggleButton(folderView));
      folderItem.appendChild(createViewButton(folderView));
      targetList.appendChild(folderItem);

      if (!expandedFolderIds.has(folderView.id)) {
        continue;
      }

      for (const childView of getVisibleChildFeedViews(folderView.id)) {
        const childItem = createNode('li');
        childItem.appendChild(createViewButton(childView, ['is-child']));
        targetList.appendChild(childItem);
      }
    }
  }

  function renderSidebarSummary() {
    const activeView = getActiveView();
    if (!activeView) {
      sidebarCurrentTitle.textContent = 'All items';
      sidebarCurrentMeta.textContent = 'Choose a stream to load article previews.';
      articlesHeading.textContent = 'All items';
      renderMarkAllAsReadAction();
      return;
    }

    const parentFolderView = getParentFolderView(activeView);
    const summaryParts = [];
    if (activeView.kind === 'recommended') summaryParts.push('Articles matched to your interests');
    if (activeView.kind === 'folder') {
      summaryParts.push(getChildFeedViews(activeView.id).length + ' feeds');
    } else if (parentFolderView) {
      summaryParts.push(parentFolderView.title);
    }
    if (activeView.kind === 'unread') {
      summaryParts.push('Unread only');
    } else if (activeView.kind === 'today') {
      summaryParts.push('Received today');
    } else if (activeView.kind === 'last-7-days') {
      summaryParts.push('Received in the last 7 days');
    } else if (activeView.kind === 'recent') {
      summaryParts.push('Read items');
    } else if (activeView.kind === 'starred') {
      summaryParts.push('Saved with a star');
    } else if (activeView.kind === 'saved') {
      summaryParts.push(savedFilters.status === 'archive' ? 'Archive' : 'Saved to read');
    } else if (activeView.kind === 'all') {
      summaryParts.push('Everything');
    }

    sidebarCurrentTitle.textContent = activeView.title;
    sidebarCurrentMeta.textContent = summaryParts.join(' · ') || 'Choose a stream to load article previews.';
    articlesHeading.textContent = isCardsLook() && cardsHomeShown ? 'Home' : activeView.title;
    renderReaderBackButton();
    renderMarkAllAsReadAction();
  }

  function renderFeeds() {
    renderArticleQueryControls();
    clearElement(viewsList);
    clearElement(foldersList);
    clearElement(feedsList);
    renderSidebarSummary();
    renderHomeRow();
    renderCardsHome();

    if (views.length === 0) {
      if (sidebarFilterEmpty) sidebarFilterEmpty.classList.add('hidden');
      foldersStatus.textContent = 'Tagged feeds appear here.';
      feedsStatus.textContent = 'Uncategorized feeds appear here after login.';
      return;
    }

    const builtInViews = views.filter((view) => view.section === 'views');
    const unreadOnly = isUnreadFilterActive();
    const folderViews = getVisibleFolderViews();
    const uncategorizedFeedViews = getFeedViews().filter((view) => view.section === 'feeds' && shouldShowFeedInSidebar(view));
    const activeView = getActiveView();
    const activeFolderView =
      activeView?.kind === 'folder' ? activeView : getParentFolderView(activeView);

    renderViewList(viewsList, builtInViews);
    renderFolderList(foldersList, folderViews);
    renderViewList(feedsList, uncategorizedFeedViews);

    if (activeFolderView && folderViews.some((view) => view.id === activeFolderView.id)) {
      foldersStatus.textContent = getVisibleChildFeedViews(activeFolderView.id).length + ' feeds in ' + activeFolderView.title;
    } else {
      foldersStatus.textContent = folderViews.length > 0 ? 'Choose a folder.' : unreadOnly ? 'No tagged feeds with unread items.' : 'No tagged feeds yet.';
    }

    feedsStatus.textContent =
      uncategorizedFeedViews.length > 0 ? 'Uncategorized feeds' : unreadOnly ? 'No uncategorized feeds with unread items.' : 'No uncategorized feeds.';

    const hasLibraryFeeds = getFolderViews().length > 0 || getFeedViews().length > 0;
    if (sidebarFilterEmpty) {
      sidebarFilterEmpty.classList.toggle('hidden', !(unreadOnly && hasLibraryFeeds && folderViews.length === 0 && uncategorizedFeedViews.length === 0));
    }
  }

  function renderArticleQueryControls() {
    const view = getActiveView();
    if (articleSearchQuery) setSearchOpen(true);
    const savedView = view?.kind === 'saved';
    articleReadFilterSelect.value = savedView ? articleReadFilter : getArticleQuery().filter;
    articleReadFilterSelect.disabled = !view || savedView || ['unread', 'recent'].includes(view.kind) || Boolean(pendingArticleMutation);
    if (articleKindField) articleKindField.classList.toggle('hidden', savedView);
    if (articleKindFilterSelect) {
      articleKindFilterSelect.value = articleKindFilter;
      articleKindFilterSelect.disabled = !view || savedView || Boolean(pendingArticleMutation);
    }
    if (articleLengthField) articleLengthField.classList.toggle('hidden', savedView);
    if (articleLengthFilterSelect) {
      articleLengthFilterSelect.value = articleLengthFilter;
      articleLengthFilterSelect.disabled = !view || savedView || Boolean(pendingArticleMutation);
    }
    const timeBoxSummary = !view || savedView ? '' : client.formatArticleTimeBoxSummary(articleKindFilter, articleLengthFilter);
    if (articleOptionsSummary) articleOptionsSummary.setAttribute('data-active', timeBoxSummary ? 'true' : 'false');
    if (articleActiveFiltersBar) articleActiveFiltersBar.classList.toggle('hidden', !timeBoxSummary);
    if (articleActiveFiltersLabel) articleActiveFiltersLabel.textContent = timeBoxSummary ? 'Filtered: ' + timeBoxSummary : '';
    for (const option of articleSortSelect.querySelectorAll('option')) {
      option.hidden = ['recommended', 'score'].includes(option.value) && view?.kind !== 'recommended';
    }
    articleSortField.classList.toggle('hidden', isSectionedList(view));
    articleSortSelect.value = getListSortOrder(view);
    articleSortSelect.disabled = savedView || Boolean(pendingArticleMutation);
    renderSavedFilters();
    const bulkBlockedByLength = isClientLengthFilterActive(view) && !['above', 'below'].includes(articleBulkSelect.value);
    articleBulkButton.disabled = isOfflineReading() || session.status !== 'authenticated' || !view || savedView || Boolean(pendingArticleMutation) ||
      bulkBlockedByLength || (['above', 'below'].includes(articleBulkSelect.value) && !selectedItemId);
    articleBulkSelect.disabled = savedView;
  }

  async function clearArticleTimeBoxFilters() {
    if (articleKindFilter === 'all' && articleLengthFilter === 'any') return;
    if (articleKindFilterSelect) articleKindFilterSelect.value = 'all';
    if (articleLengthFilterSelect) articleLengthFilterSelect.value = 'any';
    await changeArticleQuery();
  }

  async function changeArticleQuery() {
    if (pendingArticleMutation?.kind === 'bulk') return;
    clearKeptItemIds();
    saveActiveViewState();
    const query = articleSearchInput.value.trim();
    const filter = ['unread', 'read'].includes(articleReadFilterSelect.value) ? articleReadFilterSelect.value : 'all';
    const kind = articleKindFilterSelect && ['text', 'video'].includes(articleKindFilterSelect.value) ? articleKindFilterSelect.value : 'all';
    const length = articleLengthFilterSelect && ['short', 'medium', 'long'].includes(articleLengthFilterSelect.value) ? articleLengthFilterSelect.value : 'any';
    const sort = articleSortSelect.value;
    const currentView = getActiveView();
    articleSearchQuery = query.slice(0, 200);
    if (!['unread', 'recent'].includes(currentView?.kind)) articleReadFilter = filter;
    if (currentView?.kind !== 'saved') {
      articleKindFilter = kind;
      articleLengthFilter = length;
    }
    if (currentView?.kind === 'recommended') recommendationSort = ['recommended','score','oldest','newest'].includes(sort) ? sort : 'recommended';
    else if (!isSectionedList(currentView)) articleSortOrder = sort === 'oldest' ? 'oldest' : 'newest';
    heldReaderArticle = null;
    articleQueryStatus.textContent = query ? 'Searching ' + currentView.title + ' for “' + articleSearchQuery + '”.' : '';
    await loadActiveView();
  }

  function revealKeyboardSelectedRow() {
    const reveal = keyboardRevealSelection;
    if (!reveal || reveal.itemId !== selectedItemId || reveal.viewId !== activeViewId || reveal.generation !== accountGeneration) {
      keyboardRevealSelection = null;
      return;
    }
    const button = findArticleRowButton(selectedItemId);
    if (button && typeof button.scrollIntoView === 'function') button.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }

  function renderArticles() {
    renderOfflineBanner();
    const special = editorial.isView(activeViewId) && session.status === 'authenticated';
    articlesList.classList.toggle('is-editorial', special);
    readerGrid.setAttribute('data-editorial', String(special));
    if (special) {
      articlesList.classList.remove('is-front-page', 'is-cards');
      readerGrid.setAttribute('data-page', isCardsLook() && cardsHomeShown ? 'home' : 'list');
      articlesStatus.textContent = '';
      renderedArticleCards = [];
      editorial.highlight(selectedItemId);
      renderArticleWindowControls();
      renderMarkAllAsReadAction();
      return;
    }
    const preservedScrollTop = getArticleScrollTop();
    const visibleItemIds = getVisibleItemIds();
    if (!hasHeldReaderSelection() && (!selectedItemId || !visibleItemIds.includes(selectedItemId))) {
      selectedItemId = visibleItemIds.find((id) => loadedItemsById[id]) || null;
      const state = getViewState(activeViewId, false);
      if (state) state.selectedItemId = selectedItemId;
      if (pendingKeyboardWindowStep) {
        if (pendingKeyboardWindowStep.viewId !== activeViewId || pendingKeyboardWindowStep.windowStart !== state?.windowStart) {
          pendingKeyboardWindowStep = null;
        } else if (selectedItemId) {
          const drawn = getSectionLayout(visibleItemIds)?.order || getFrontPageLayout(visibleItemIds)?.order;
          selectedItemId = drawn?.find((id) => loadedItemsById[id]) || selectedItemId;
          if (state) state.selectedItemId = selectedItemId;
          noteArticleOpened(selectedItemId, true);
          noteCardsStoryOpened(selectedItemId);
        }
      }
    }
    renderArticleWindowControls();
    // Today, Last 7 Days and Starred enable Mark all from the loaded list, so it follows each render.
    renderMarkAllAsReadAction();
    const entries = client.buildArticleListEntries({
      itemIds: visibleItemIds,
      loadedItemsById,
    });
    visiblePreviewSources=new Set(entries.map(entry=>entry.heroImageUrl).filter(Boolean));

    // Folder sections grow in place (a page lands, a section opens), so their
    // list keeps its first visible row where it was rather than its offset.
    const listIdentity = getViewQueryKey(activeViewId) + '@' + (getViewState(activeViewId, false)?.windowStart || 0);
    const folderAnchor = renderedArticleListIdentity === listIdentity ? captureFolderListAnchor() : null;
    renderedArticleListIdentity = listIdentity;
    clearElement(articlesList);
    renderedArticleCards = [];
    // Cards draws every list but Read It Later as cards on the grouped page, and
    // the smart views as the Front Page.
    const savedView = isSavedView();
    const cardsMode = isCardsLook() && !savedView;
    const frontPageList = cardsMode && entries.length > 0 && isFrontPageList();
    articlesList.classList.toggle('is-cards', cardsMode && !frontPageList);
    articlesList.classList.toggle('is-front-page', frontPageList);
    readerGrid.setAttribute('data-page', isCardsLook() && cardsHomeShown ? 'home' : frontPageList ? 'front-page' : cardsMode ? 'cards' : 'list');

    if (entries.length === 0) {
      const activeView = getActiveView();
      const hasTimeBoxFilter = !savedView && (articleKindFilter !== 'all' || articleLengthFilter !== 'any');
      articlesStatus.textContent =
        (isTimeWindowView() || isClientLengthFilterActive(activeView)) && (inFlightContentIds.length > 0 || isLoadingItemIdsPage)
          ? 'Loading articles…'
          : activeView?.kind === 'saved'
            ? savedEmptyMessage()
          : activeView && hasTimeBoxFilter
            ? 'No articles in ' + activeView.title + ' match these filters.'
          : activeView
            ? 'No articles in ' + activeView.title + '.'
            : 'Choose a feed to load article previews.';
      loadMoreButton.disabled = inFlightContentIds.length > 0 || isLoadingItemIdsPage;
      loadMoreButton.classList.toggle('hidden', !shouldContinueLoadingWindow());
      restoreArticleScrollTop(preservedScrollTop);
      return;
    }

    articlesStatus.textContent = entries.length + (savedView ? ' saved item' : ' article') + (entries.length === 1 ? '' : 's');
    const listKey = getViewQueryKey(activeViewId);
    if (!fullRowIdsByList.has(listKey)) fullRowIdsByList.set(listKey, new Set());
    const fullRowIds = fullRowIdsByList.get(listKey);
    const windowStart = getViewState(activeViewId, false)?.windowStart || 0;
    const folderLayout = getSectionLayout(visibleItemIds);
    // A folder highlights the copy the reader clicked, or every copy of a story
    // chosen from the keyboard.
    const chosenKey = folderLayout ? getSelectedCopyKey() : null;
    const selectedRowKey = chosenKey && folderLayout.rows.some((row) => row.id === selectedItemId && row.key === chosenKey) ? chosenKey : null;
    // One row per story shown; a story in two folder sections gets two rows,
    // both with its id and its first position.
    // In Cards a row goes into its card's list; a card row never turns compact.
    const appendArticleRow = (entry, row, container = articlesList) => {
      const article = loadedItemsById[entry.id];
      const isRead = getArticleState(article, 'read');
      const isStarred = getArticleState(article, 'starred');
      const isCompact = !savedView && !cardsMode && isRead && entry.id !== selectedItemId && !fullRowIds.has(entry.id);
      // Only a loaded row counts as shown: a placeholder has no read state yet.
      if (article && !savedView && !cardsMode && !isCompact) fullRowIds.add(entry.id);
      const listItem = createNode('li', row.sectionKey ? { attributes: { 'data-row-key': row.sectionKey + ':' + entry.id } } : undefined);
      const button = createNode('button', {
        classNames: [
          'article-card',
          isRead ? 'is-read' : '',
          entry.id === selectedItemId && (!selectedRowKey || row.sectionKey === selectedRowKey) &&
            (!cardsMode || isCardsStoryOpenedHere(entry.id)) ? 'is-active' : '',
          isCompact ? 'is-compact' : '',
          savedView && article ? 'saved-card' : articleListMode !== 'titles' && !isCompact && entry.heroImageUrl ? 'has-hero-image' : 'is-text-only',
        ],
        attributes: {
          type: 'button',
          'data-item-id': entry.id,
          'data-read': isRead ? 'true' : 'false',
          'data-starred': isStarred ? 'true' : 'false',
        },
      });
      renderedArticleCards.push({ id: entry.id, node: button, position: row.position,
        ...(row.section ? { section: row.section } : {}), ...(cardsMode ? { row: row.frontPage ? 'front-page' : 'card' } : {}) });
      button.addEventListener('click', () => {
        if (isCardsLook() && !isCardsStoryOpen()) cardsScrollMemory = { identity: renderedArticleListIdentity, scrollTop: getArticleScrollTop() };
        setMobilePane('reader', true);
        void selectArticle(entry.id, row.sectionKey ? { sectionKey: row.sectionKey } : undefined);
        // The story may already sit in the hidden reader (Cards selects the first one).
        if (isCardsLook()) maybeAutoMarkRead();
      });
      button.addEventListener('contextmenu', (event) => { openArticleContextMenu(entry.id, button, event, row.sectionKey); });
      if (savedView && article) {
        appendSavedCard(button, article, entry);
        listItem.appendChild(button);
        container.appendChild(listItem);
        return;
      }
      if (cardsMode) {
        if (row.frontPage) appendFrontPageStory(button, article, entry, row.frontPage, isStarred);
        else appendCardStory(button, article, entry, row, isStarred);
        listItem.appendChild(button);
        container.appendChild(listItem);
        return;
      }

      const cardGrid = createNode('span', { classNames: ['article-card-grid'] });
      const copy = createNode('span', { classNames: ['article-card-copy'] });
      copy.appendChild(createArticleTitle(entry, isStarred));
      if (!isCompact && getActiveView()?.kind === 'recommended' && recommendationDetails.has(entry.id)) {
        const detail = recommendationDetails.get(entry.id);
        copy.appendChild(createNode('span', {classNames:['article-meta'], text: (detail.discovery?.exploring ? 'Exploring · ' : '') + (detail.discovery?.coverage?.length ? '+' + detail.discovery.coverage.length + ' other versions · ' : '') + 'Score ' + Number(detail.score || 0).toFixed(1) + (detail.explanation ? ' · ' + (typeof detail.explanation === 'string' ? detail.explanation : JSON.stringify(detail.explanation)) : '')}));
      }
      if (articleListMode !== 'titles' && !isCompact && entry.preview) {
        copy.appendChild(createNode('span', { classNames: ['article-preview'], text: entry.preview }));
      }
      if (articleListMode !== 'titles') {
        const meta = createArticleMeta(entry, { source: row.showSource ? entry.feedTitle : null });
        if (meta) copy.appendChild(meta);
      }
      cardGrid.appendChild(copy);
      if (articleListMode !== 'titles' && !isCompact && entry.heroImageUrl && showsPreviewImages()) {
        cardGrid.appendChild(createPreviewImage(entry.heroImageUrl, ['article-hero']));
      }
      button.appendChild(cardGrid);
      listItem.appendChild(button);
      container.appendChild(listItem);
    };
    // A folder shows sections (Today, Last 7 Days, one per feed). Headers and
    // "N more" rows are not articles: they are not in renderedArticleCards, so
    // selection, keys and impressions skip them.
    if (frontPageList) {
      appendFrontPage(entries, getFrontPageLayout(visibleItemIds), windowStart, appendArticleRow);
    } else if (cardsMode) {
      appendCards(entries, folderLayout, windowStart, appendArticleRow);
    } else if (folderLayout) {
      const entryById = new Map(entries.map((entry) => [entry.id, entry]));
      const positions = new Map(folderLayout.order.map((id, index) => [id, windowStart + index]));
      for (const section of folderLayout.sections) {
        articlesList.appendChild(createFolderSectionHeader(section));
        for (const id of section.itemIds) {
          appendArticleRow(entryById.get(id), { showSource: section.kind !== 'feed', position: positions.get(id),
            section: folderLayout.firstSections.get(id), sectionKey: section.key });
        }
        if (section.hiddenCount > 0) articlesList.appendChild(createFolderSectionMoreRow(section));
      }
      for (const id of folderLayout.unloadedIds) appendArticleRow(entryById.get(id), { showSource: true, position: positions.get(id), sectionKey: 'loading' });
    } else {
      entries.forEach((entry, index) => appendArticleRow(entry, { showSource: true, position: windowStart + index }));
    }

    loadMoreButton.disabled = inFlightContentIds.length > 0 || isLoadingItemIdsPage;
    loadMoreButton.classList.toggle(
      'hidden',
      !shouldContinueLoadingWindow(),
    );
    restoreArticleScrollTop(preservedScrollTop);
    if (activeViewId === 'for-you') editorial.badges(renderedArticleCards.map(card => ({
      id: loadedItemsById[card.id]?.nativeId, node: card.node,
    })));
    restoreFolderListAnchor(folderAnchor);
    revealKeyboardSelectedRow();
    refreshArticleContextMenu();
  }

  // The feed view a folder section opens: the copy under the open folder when
  // the feed sits in several folders.
  function findFolderSectionFeedView(streamId) {
    const folderId = getActiveView()?.id;
    const feedViews = views.filter((view) => view.kind === 'feed' && view.streamId === streamId);
    return feedViews.find((view) => view.parentId === folderId) || feedViews[0] || null;
  }

  // Sections of the open list's loaded window: a folder's (Today, Last 7 Days,
  // one per feed), and in Cards a single feed's days (Today, Yesterday,
  // Earlier). Null for any other list, and for search results in Cards, which
  // are flat. The order is each story once, at its first appearance: what keys
  // walk and where impressions are counted. Stories without a body yet follow the sections.
  function getSectionLayout(visibleItemIds = getVisibleItemIds()) {
    const view = getActiveView();
    const byDay = view?.kind === 'feed';
    if (!isSectionedList(view) || (isCardsLook() && articleSearchQuery)) return null;
    const build = (expanded) => byDay
      ? client.buildFeedDaySections(items, Date.now(), { expanded })
      : client.buildFolderSections(items, Date.now(), { expanded });
    const feedTitles = new Map(views.filter((candidate) => candidate.kind === 'feed').map((candidate) => [candidate.streamId, candidate.title]));
    const items = [];
    const unloadedIds = [];
    for (const id of visibleItemIds) {
      const item = loadedItemsById[id];
      if (!item || typeof item.published !== 'number' || !Number.isFinite(item.published)) {
        unloadedIds.push(id);
        continue;
      }
      // A feed the library does not list keeps the title the story came with.
      const streamId = item.origin?.streamId || '';
      items.push({ id, published: item.published, streamId, feedTitle: feedTitles.get(streamId) || item.origin?.title || 'Unknown feed' });
    }
    let sections = build(expandedFolderSections.get(view.id));
    // The open story must keep a row (newer stories can push it behind "N more"):
    // its first section opens, and stays open like one the reader opened.
    const isDrawn = (id) => sections.some((section) => section.itemIds.includes(id));
    if (selectedItemId && items.some((item) => item.id === selectedItemId) && !isDrawn(selectedItemId)) {
      const everyKey = new Set(sections.map((section) => section.key));
      const holder = build(everyKey).find((section) => section.itemIds.includes(selectedItemId));
      if (holder) {
        if (!expandedFolderSections.has(view.id)) expandedFolderSections.set(view.id, new Set());
        expandedFolderSections.get(view.id).add(holder.key);
        sections = build(expandedFolderSections.get(view.id));
      }
    }
    const order = [];
    const firstSections = new Map();
    // Every drawn row in order, a story once per section that shows it.
    const rows = [];
    for (const section of sections) {
      for (const id of section.itemIds) {
        rows.push({ id, key: section.key });
        if (firstSections.has(id)) continue;
        // The reading log names a feed's days 'day', apart from a folder's Today.
        firstSections.set(id, byDay ? 'day' : section.kind);
        order.push(id);
      }
    }
    for (const id of unloadedIds) rows.push({ id, key: 'loading' });
    order.push(...unloadedIds);
    return { sections, order, firstSections, unloadedIds, rows };
  }

  function getSelectedCopyKey() {
    return selectedCopy && selectedCopy.itemId === selectedItemId ? selectedCopy.key : null;
  }

  // The drawn row of a story: the copy under key when it is drawn, else the first.
  function findFolderRowIndex(layout, itemId, key) {
    const index = key ? layout.rows.findIndex((row) => row.id === itemId && row.key === key) : -1;
    return index >= 0 ? index : layout.rows.findIndex((row) => row.id === itemId);
  }

  // The stories drawn above and below one copy of a story, each once, without
  // the story itself (its other copy may sit on either side).
  function splitFolderRowsAt(layout, itemId, key) {
    const index = findFolderRowIndex(layout, itemId, key);
    if (index < 0) return null;
    const ids = (rows) => [...new Set(rows.map((row) => row.id))].filter((id) => id !== itemId);
    return { above: ids(layout.rows.slice(0, index)), below: ids(layout.rows.slice(index + 1)) };
  }

  // Today, Last 7 Days and Older are plain labels; a feed's label carries its
  // icon and opens that feed. In a card the label is the card's header.
  function createFolderSectionHeader(section, tagName = 'li') {
    const header = createNode(tagName, {
      classNames: ['article-feed-header', section.kind === 'feed' ? '' : 'is-' + section.kind],
      attributes: { 'data-section-key': section.key, 'data-row-key': section.key },
    });
    const feedView = section.kind === 'feed' && section.streamId ? findFolderSectionFeedView(section.streamId) : null;
    const target = feedView
      ? createNode('button', { classNames: ['article-feed-header-button'], attributes: { type: 'button', 'data-feed-stream': section.streamId, 'aria-label': 'Open ' + section.title } })
      : header;
    if (feedView?.iconUrl) target.appendChild(createNode('img', { classNames: ['feed-icon'], attributes: { src: feedView.iconUrl, alt: '', width: '14', height: '14' } }));
    target.appendChild(createNode('span', { classNames: ['article-feed-header-title'], text: section.title }));
    if (feedView) {
      target.addEventListener('click', () => {
        setMobilePane('stream', true);
        void selectView(feedView.id);
      });
      header.appendChild(target);
    }
    return header;
  }

  // The list's rows in order: stories, section labels and "N more" rows,
  // looking inside the cards in Cards.
  function getArticleRowItems() {
    const rows = [];
    const visit = (parent) => {
      for (const child of parent.children) {
        if (['cards-card', 'cards-card-list', 'front-page', 'front-page-lead', 'front-page-grid'].some((name) => child.classList?.contains(name))) visit(child);
        else rows.push(child);
      }
    };
    visit(articlesList);
    return rows;
  }

  // The first folder row on screen and how far below the list's top it sits.
  function captureFolderListAnchor() {
    const container = getArticleScrollContainer();
    if (!container || typeof container.getBoundingClientRect !== 'function') return null;
    const top = container.getBoundingClientRect().top;
    for (const row of getArticleRowItems()) {
      const key = row.getAttribute('data-row-key');
      if (!key || typeof row.getBoundingClientRect !== 'function') continue;
      const rect = row.getBoundingClientRect();
      if (rect.bottom > top) return { key, offset: rect.top - top };
    }
    return null;
  }

  // Scrolls so the anchored row sits where it was before the list was rebuilt.
  function restoreFolderListAnchor(anchor) {
    const container = getArticleScrollContainer();
    if (!anchor || !container || typeof container.getBoundingClientRect !== 'function') return;
    for (const row of getArticleRowItems()) {
      if (row.getAttribute('data-row-key') !== anchor.key || typeof row.getBoundingClientRect !== 'function') continue;
      const delta = row.getBoundingClientRect().top - container.getBoundingClientRect().top - anchor.offset;
      if (delta) container.scrollTop += delta;
      return;
    }
  }

  // "N more" shows the rest of the section's loaded stories in place.
  function createFolderSectionMoreRow(section, tagName = 'li') {
    const row = createNode(tagName, { classNames: ['article-section-more'], attributes: { 'data-row-key': 'more:' + section.key } });
    const button = createNode('button', {
      classNames: ['article-more-button'],
      text: section.hiddenCount + ' more',
      attributes: { type: 'button', 'data-section-key': section.key, 'aria-label': 'Show ' + section.hiddenCount + ' more in ' + section.title },
    });
    button.addEventListener('click', () => {
      const folderId = getActiveView()?.id;
      if (!folderId) return;
      if (!expandedFolderSections.has(folderId)) expandedFolderSections.set(folderId, new Set());
      expandedFolderSections.get(folderId).add(section.key);
      renderArticles();
    });
    row.appendChild(button);
    return row;
  }

  // Cards: a folder's sections or a feed's days as cards (Today across the
  // page, the others in a grid, Older as a label over the older feeds), or one
  // card of every story for any other list and for search. The stories are the
  // list's own rows, so selection, keys, menus and impressions work as in Reeder.
  function appendCards(entries, layout, windowStart, appendArticleRow) {
    const view = getActiveView();
    const bar = getCardBarColor(view);
    const createCard = (classNames) => {
      const card = createNode('li', { classNames: ['cards-card'].concat(classNames) });
      if (bar) card.style.setProperty('--bar', bar);
      return card;
    };
    const createCardList = () => createNode('ul', { classNames: ['list-reset', 'cards-card-list'] });
    if (!layout) {
      const card = createCard(['is-wide', 'is-flat']);
      const list = card.appendChild(createCardList());
      entries.forEach((entry, index) => appendArticleRow(entry, { showSource: true, position: windowStart + index }, list));
      articlesList.appendChild(card);
      return;
    }
    const entryById = new Map(entries.map((entry) => [entry.id, entry]));
    const positions = new Map(layout.order.map((id, index) => [id, windowStart + index]));
    for (const section of layout.sections) {
      if (section.kind === 'older-header') {
        articlesList.appendChild(createFolderSectionHeader(section));
        continue;
      }
      const card = createCard(['is-' + section.kind, view?.kind === 'folder' && section.kind === 'today' ? 'is-wide' : '']);
      card.appendChild(createFolderSectionHeader(section, 'div'));
      const list = card.appendChild(createCardList());
      for (const id of section.itemIds) {
        // Today and Last 7 Days name each story's feed; a feed's card and a feed's days need not.
        appendArticleRow(entryById.get(id), { showSource: view?.kind === 'folder' && section.kind !== 'feed', position: positions.get(id),
          section: layout.firstSections.get(id), sectionKey: section.key }, list);
      }
      if (card.classList.contains('is-wide') && list.children.length > 1) {
        // Two columns, filled down then across: the second starts without a hairline.
        const rows = Math.ceil(list.children.length / 2);
        list.style.setProperty('--rows', String(rows));
        list.children[rows]?.classList.add('is-column-start');
      }
      if (section.hiddenCount > 0) card.appendChild(createFolderSectionMoreRow(section, 'div'));
      articlesList.appendChild(card);
    }
    if (layout.unloadedIds.length > 0) {
      const card = createCard(['is-wide', 'is-loading']);
      const list = card.appendChild(createCardList());
      for (const id of layout.unloadedIds) appendArticleRow(entryById.get(id), { showSource: true, position: positions.get(id), sectionKey: 'loading' }, list);
      articlesList.appendChild(card);
    }
  }

  // A story in a card: its feed as a coloured kicker (where a card mixes
  // feeds), a headline in the reading face and one meta line. No preview or image.
  function appendCardStory(button, article, entry, row, isStarred) {
    const copy = createNode('span', { classNames: ['article-card-copy'] });
    if (row.showSource && entry.feedTitle) copy.appendChild(createArticleKicker(article, entry));
    copy.appendChild(createArticleTitle(entry, isStarred));
    // The kicker names the feed, so the meta line is the time, then the length.
    const meta = createArticleMeta(entry, { source: null, timeFirst: true });
    if (meta) copy.appendChild(meta);
    button.appendChild(copy);
  }

  // A story's feed name over its headline, in the feed's colour.
  function createArticleKicker(article, entry) {
    const kicker = createNode('span', { classNames: ['article-kicker'], text: entry.feedTitle });
    kicker.style.setProperty('--kicker', kickerColor(getKickerColorIndex(article?.origin?.streamId || entry.feedTitle)));
    return kicker;
  }

  // A list or card row's headline: the star, the title and a Paywall label.
  function createArticleTitle(entry, isStarred) {
    const title = createNode('span', { classNames: ['article-title'] });
    if (isStarred) title.appendChild(createNode('span', { classNames: ['article-star'], text: '★', attributes: { 'aria-label': 'Starred' } }));
    title.appendChild(createNode('span', { classNames: ['article-title-text'], text: entry.title }));
    if (entry.isPaywalled) title.appendChild(createNode('span', { classNames: ['article-paywall'], text: 'Paywall' }));
    return title;
  }

  // A list or card row's meta line, with the full timestamp on hover: the feed
  // (where the row names it), the reading length and the time. Null when empty.
  function createArticleMeta(entry, { source, timeFirst = false }) {
    const listTime = client.formatArticleListTime(entry.published);
    const readingLength = showReadingTime ? entry.readingLength : null;
    if (!source && !listTime && !readingLength) return null;
    const meta = createNode('span', { classNames: ['article-meta'], attributes: { title: formatTimestamp(entry.published) } });
    const time = listTime ? createNode('span', { classNames: ['article-time'], text: listTime }) : null;
    if (source) meta.appendChild(createNode('span', { classNames: ['article-source'], text: source }));
    if (time && timeFirst) meta.appendChild(time);
    if (readingLength) meta.appendChild(createNode('span', { classNames: ['article-length'], text: readingLength }));
    if (time && !timeFirst) meta.appendChild(time);
    return meta;
  }

  // Whether list pictures load at all: Ask shows none until the reader asks.
  function showsPreviewImages() {
    return articleListMode !== 'titles' && (!readingPreferences || readingPreferences.imagePolicy !== 'ask');
  }

  // A story's picture in a list, under the image policy: Proxy loads it through
  // the reading proxy, never from its own address.
  // onUnavailable runs when the proxy gives no picture (no load or error event follows).
  function createPreviewImage(url, classNames, onUnavailable) {
    const proxied = readingPreferences?.imagePolicy === 'proxy';
    const image = createNode('img', { classNames, attributes: { ...(proxied ? {} : { src: url }), alt: '', loading: 'lazy', 'data-card-hero': 'true' } });
    if (proxied) void preparePreviewImage(image, url).then((shown) => { if (shown === false) onUnavailable?.(); });
    return image;
  }

  // Whether a Front Page picture is worth drawing at this width: unknown until it loads.
  function frontPageImageFits(url, minimumWidth) {
    const size = previewImageSizes.get(url);
    if (!size) return true;
    return size !== 'failed' && client.isEditorialImage(size.width, size.height, minimumWidth);
  }

  function rememberPreviewImageSize(url, size) {
    previewImageSizes.delete(url);
    previewImageSizes.set(url, size);
    if (previewImageSizes.size > 1000) previewImageSizes.delete(previewImageSizes.keys().next().value);
  }

  // A lead whose picture turned out unusable gives way to a story with one.
  function queueFrontPageRelayout() {
    if (frontPageRelayoutQueued) return;
    frontPageRelayoutQueued = true;
    setTimeout(() => {
      frontPageRelayoutQueued = false;
      if (isFrontPageList()) renderArticles();
    }, 0);
  }

  function getHeroImageUrl(item) {
    if (!item) return null;
    if (!heroImageUrls.has(item)) heroImageUrls.set(item, client.selectArticleHeroImageUrl(item.content?.content));
    return heroImageUrls.get(item);
  }

  // In Cards the smart views are the Front Page; search results stay one flat card.
  const frontPageViewKinds = new Set(['all', 'unread', 'today', 'last-7-days', 'recent', 'starred', 'recommended']);
  function isFrontPageList(view = getActiveView()) {
    return isCardsLook() && frontPageViewKinds.has(view?.kind) && !articleSearchQuery;
  }

  // The Front Page's pages for the open list: a lead (an early story with a
  // picture) over a grid, thirteen stories a page. Null for any other list.
  function getFrontPageLayout(visibleItemIds = getVisibleItemIds()) {
    if (!isFrontPageList()) return null;
    const pictures = showsPreviewImages();
    const hasImage = (id) => {
      const url = pictures ? getHeroImageUrl(loadedItemsById[id]) : null;
      return Boolean(url) && frontPageImageFits(url, 320);
    };
    const pinned = frontPagePins?.listKey === getViewQueryKey(activeViewId) ? frontPagePins.leads : undefined;
    return client.buildFrontPagePages(visibleItemIds.map((id) => ({ id, hasImage: hasImage(id) })), { pinnedLeads: pinned });
  }

  // The Front Page: a masthead, then each page's lead and grid. Every story is
  // a list row, so selection, keys, menus and impressions work as elsewhere.
  function appendFrontPage(entries, layout, windowStart, appendArticleRow) {
    articlesList.appendChild(createFrontPageMasthead(getActiveView()));
    const entryById = new Map(entries.map((entry) => [entry.id, entry]));
    let position = windowStart;
    for (const page of layout.pages) {
      const pageItem = createNode('li', { classNames: ['front-page'] });
      const lead = pageItem.appendChild(createNode('ul', { classNames: ['list-reset', 'front-page-lead'] }));
      appendArticleRow(entryById.get(page.lead), { showSource: true, position: position++, frontPage: 'lead' }, lead);
      if (page.grid.length > 0) {
        const grid = pageItem.appendChild(createNode('ul', { classNames: ['list-reset', 'front-page-grid'] }));
        for (const id of page.grid) appendArticleRow(entryById.get(id), { showSource: true, position: position++, frontPage: 'column' }, grid);
      }
      articlesList.appendChild(pageItem);
    }
  }

  // The view's name between rules, over the date and, where the view has one, its unread count.
  function createFrontPageMasthead(view) {
    const masthead = createNode('li', { classNames: ['front-page-masthead'] });
    // The stream heading still names the list for assistive technology.
    masthead.appendChild(createNode('p', { classNames: ['front-page-title'], text: view?.title || '', attributes: { 'aria-hidden': 'true' } }));
    const counted = ['all', 'unread', 'today', 'last-7-days'].includes(view?.kind);
    const dateline = formatCardsDateline(counted ? view.unreadCount : 0, 'long');
    masthead.appendChild(createNode('p', { classNames: ['front-page-dateline'], text: dateline }));
    return masthead;
  }

  // A Front Page story: its picture (a lead's beside the text on a wide page),
  // the feed kicker, the headline, a lead's deck and the meta line. A picture
  // that turns out to be a logo or banner is dropped once it loads.
  function appendFrontPageStory(button, article, entry, role, isStarred) {
    button.classList.add('front-page-story', role === 'lead' ? 'is-lead' : 'is-column');
    const url = entry.heroImageUrl;
    const minimumWidth = role === 'lead' ? 320 : 140;
    if (url && showsPreviewImages() && frontPageImageFits(url, minimumWidth)) {
      const drop = (size) => {
        rememberPreviewImageSize(url, size);
        image.classList.add('hidden');
        button.classList.remove('has-image');
        if (role === 'lead') queueFrontPageRelayout();
      };
      const image = createPreviewImage(url, ['front-page-image'], () => drop('failed'));
      image.addEventListener('load', () => {
        const size = { width: image.naturalWidth, height: image.naturalHeight };
        if (client.isEditorialImage(size.width, size.height, minimumWidth)) rememberPreviewImageSize(url, size);
        else drop(size);
      });
      image.addEventListener('error', () => drop('failed'));
      button.classList.add('has-image');
      button.appendChild(image);
    }
    const copy = createNode('span', { classNames: ['front-page-copy'] });
    if (entry.feedTitle) copy.appendChild(createArticleKicker(article, entry));
    copy.appendChild(createArticleTitle(entry, isStarred));
    const deck = role === 'lead' ? client.frontPageDeck(entry.preview) : '';
    if (deck) copy.appendChild(createNode('span', { classNames: ['front-page-deck'], text: deck }));
    const meta = createArticleMeta(entry, { source: null, timeFirst: true });
    if (meta) copy.appendChild(meta);
    button.appendChild(copy);
  }

  // Read It Later row: thumbnail, serif title, then source · length · saved age. No preview text.
  function appendSavedCard(button, article, entry) {
    const thumbnail = articleListMode === 'titles' ? null : client.savedThumbnailUrl(article);
    const grid = createNode('span', { classNames: ['saved-card-grid'] });
    if (thumbnail && (!readingPreferences || readingPreferences.imagePolicy !== 'ask')) {
      const image = createNode('img', { classNames: ['saved-thumbnail'], attributes: {
        ...(readingPreferences?.imagePolicy === 'proxy' ? {} : { src: thumbnail }), alt: '', loading: 'lazy', 'data-saved-thumbnail': 'true',
      } });
      grid.appendChild(image);
      if (readingPreferences?.imagePolicy === 'proxy') void preparePreviewImage(image, thumbnail);
    }
    const copy = createNode('span', { classNames: ['saved-card-copy'] });
    copy.appendChild(createNode('span', { classNames: ['article-title', 'saved-title'], text: entry.title }));
    const meta = createNode('span', { classNames: ['saved-meta'] });
    const source = client.savedSourceLabel(article);
    const length = showReadingTime ? client.formatReadingLength(article) : null;
    const age = client.formatSavedAge(article.published, Date.now());
    if (source) meta.appendChild(createNode('span', { classNames: ['article-source'], text: source }));
    if (length) meta.appendChild(createNode('span', { classNames: ['article-length'], text: length }));
    if (age) meta.appendChild(createNode('span', { classNames: ['article-time'], text: age, attributes: { title: 'Saved ' + formatTimestamp(article.published) } }));
    if (article.extractionState === 'failed') meta.appendChild(createNode('span', { classNames: ['saved-state'], text: 'Original only' }));
    copy.appendChild(meta);
    grid.appendChild(copy);
    button.appendChild(grid);
  }

  // Filters, search and Archive each get their own empty message; "nothing
  // saved yet" only before the first save creates the Read It Later feed.
  function savedEmptyMessage() {
    if (isLoadingItemIdsPage || inFlightContentIds.length) return 'Loading saved items…';
    if (articleSearchQuery || savedFilters.kind !== 'all' || savedFilters.length !== 'any') return 'Nothing saved matches these filters.';
    if (savedFilters.status === 'archive') return 'Nothing archived yet.';
    if (getActiveView()?.feedStreamId) return 'All caught up. Finished items are in Archive.';
    return 'Nothing saved yet. Right-click a link in an article and choose Read It Later.';
  }

  function readStoredSavedFilters() {
    try { return client.normalizeSavedFilters(JSON.parse(window.localStorage.getItem(savedFiltersStorageKey) || 'null')); }
    catch (_error) { return client.normalizeSavedFilters(null); }
  }

  function renderSavedFilters() {
    const visible = isSavedView();
    savedFiltersBar.classList.toggle('hidden', !visible);
    if (!visible) return;
    savedStatusUnreadButton.setAttribute('aria-pressed', savedFilters.status === 'unread' ? 'true' : 'false');
    savedStatusArchiveButton.setAttribute('aria-pressed', savedFilters.status === 'archive' ? 'true' : 'false');
    savedKindFilter.value = savedFilters.kind;
    savedLengthFilter.value = savedFilters.length;
    savedSortSelect.value = savedFilters.sort;
    const busy = pendingArticleMutation?.kind === 'bulk';
    savedStatusUnreadButton.disabled = busy;
    savedStatusArchiveButton.disabled = busy;
  }

  // Filter and sort choices persist per device; each is part of the server query.
  async function changeSavedFilters(next) {
    if (pendingArticleMutation?.kind === 'bulk') return;
    if (isSavedView()) saveActiveViewState();
    const previousQueryKey = isSavedView() ? getViewQueryKey(activeViewId) : '';
    savedFilters = client.normalizeSavedFilters({ ...savedFilters, ...next });
    try { window.localStorage.setItem(savedFiltersStorageKey, JSON.stringify(savedFilters)); } catch (_error) {}
    if (!isSavedView() || getViewQueryKey(activeViewId) === previousQueryKey) return;
    clearKeptItemIds();
    heldReaderArticle = null;
    renderSidebarSummary();
    await loadActiveView();
  }

  // Read It Later: toast, in-article link menu, saving, extraction and removal.
  function hideToast() {
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = null;
    appToast.classList.add('hidden');
    appToast.textContent = '';
  }

  function showToast(message, tone) {
    if (toastTimer) clearTimeout(toastTimer);
    appToast.textContent = message;
    appToast.setAttribute('data-tone', tone === 'error' ? 'error' : 'info');
    appToast.classList.remove('hidden');
    toastTimer = setTimeout(hideToast, tone === 'error' ? 5000 : 2500);
  }

  async function copyText(text) {
    if (!window.navigator?.clipboard?.writeText) throw new Error('Clipboard unavailable');
    await window.navigator.clipboard.writeText(text);
  }

  async function copyLinkWithToast(url) {
    if (!url) return;
    try { await copyText(url); showToast('Link copied'); }
    catch (_error) { showToast('Could not copy the link.', 'error'); }
  }

  function openInNewTab(url) {
    if (url && typeof window.open === 'function') window.open(url, '_blank', 'noopener');
  }

  // Link text makes a better placeholder title than host + path, unless it is
  // a bare URL or a one-word "here"; extraction replaces it either way.
  function savedTitleFromLinkText(text, url) {
    const title = String(text || '').replace(/\\s+/g, ' ').trim();
    if (title.length < 4 || title.length > 300 || !/\\s/.test(title) || /^https?:\\/\\//i.test(title) || title === url) return '';
    return title;
  }

  function appOrigins() {
    const origins = [];
    for (const candidate of [window.location?.href, config.baseUrl]) {
      try { if (candidate) origins.push(new URL(candidate).origin); } catch (_error) {}
    }
    return origins;
  }

  function isLinkContextMenuOpen() {
    return Boolean(linkContextTarget);
  }

  function closeLinkContextMenu(restoreFocus) {
    if (!linkContextTarget) return;
    linkContextTarget = null;
    linkContextMenu.classList.add('hidden');
    if (restoreFocus && typeof readerFrame.focus === 'function') readerFrame.focus();
  }

  function getLinkContextMenuItems() {
    return [linkSaveButton, linkOpenButton, linkCopyButton].filter((item) => !item.disabled);
  }

  // Right-click on a link inside the article: Pigeon's menu. Shift keeps the browser's own.
  function handleFrameContextMenu(event) {
    if (event?.shiftKey) return;
    const link = event?.target?.closest?.('a[href]');
    if (!link) return;
    // In-page links (footnotes) keep the default menu; srcdoc frames resolve
    // them against the app's own URL, which is never something to save.
    const rawHref = String(link.getAttribute?.('href') || '').trim();
    if (!rawHref || rawHref.startsWith('#')) return;
    let resolved;
    try { resolved = new URL(link.href || rawHref); } catch (_error) { return; }
    if (!/^https?:$/.test(resolved.protocol) || appOrigins().includes(resolved.origin)) return;
    const url = resolved.href;
    if (typeof event.preventDefault === 'function') event.preventDefault();
    const frameRect = typeof readerFrame.getBoundingClientRect === 'function' ? readerFrame.getBoundingClientRect() : { left: 0, top: 0 };
    openLinkContextMenu({ url, title: link.textContent || '', itemId: selectedItemId }, (Number(frameRect.left) || 0) + (Number(event.clientX) || 0),
      (Number(frameRect.top) || 0) + (Number(event.clientY) || 0));
  }

  function openLinkContextMenu(target, left, top) {
    closePopoverMenus(null);
    linkContextTarget = { ...target, generation: accountGeneration };
    linkContextMenu.style.setProperty('left', left + 'px');
    linkContextMenu.style.setProperty('top', top + 'px');
    linkContextMenu.classList.remove('hidden');
    const rect = typeof linkContextMenu.getBoundingClientRect === 'function' ? linkContextMenu.getBoundingClientRect() : null;
    const viewportWidth = window.innerWidth || 0;
    const viewportHeight = window.innerHeight || 0;
    if (rect && viewportWidth && left + rect.width > viewportWidth - 8) linkContextMenu.style.setProperty('left', Math.max(8, viewportWidth - rect.width - 8) + 'px');
    if (rect && viewportHeight && top + rect.height > viewportHeight - 8) linkContextMenu.style.setProperty('top', Math.max(8, top - rect.height) + 'px');
    getLinkContextMenuItems()[0]?.focus();
  }

  function handleLinkContextMenuKeydown(event) {
    if (event.key === 'Escape' || event.key === 'Tab') {
      closeLinkContextMenu(true);
    } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      const items = getLinkContextMenuItems();
      const current = items.indexOf(document.activeElement);
      const step = event.key === 'ArrowDown' ? 1 : -1;
      items[(current + step + items.length) % items.length]?.focus();
    } else {
      if (!['Enter', ' ', 'Shift', 'Control', 'Alt', 'Meta'].includes(event.key)) closeLinkContextMenu(false);
      return false;
    }
    if (typeof event.preventDefault === 'function') event.preventDefault();
    return true;
  }

  function runLinkContextAction(action) {
    const target = linkContextTarget;
    closeLinkContextMenu(true);
    if (!target || target.generation !== accountGeneration) return;
    // The link menu only opens on links inside the article: saving one credits
    // the article the same way following the link does, once the save lands.
    if (action === 'save') void saveLink(target.url, target.title, target.itemId);
    else if (action === 'open') { noteOutboundLink(target.url, target.itemId); openInNewTab(target.url); }
    else void copyLinkWithToast(target.url);
  }

  // Saving never navigates or touches the reader; the server dedupes by URL.
  function saveLink(url, linkText, sourceItemId = null, content = null) {
    if (isOfflineReading() || window.navigator?.onLine === false) {
      showToast('You are offline. The link was not saved.', 'error');
      return Promise.resolve(false);
    }
    const existing = inFlightSaves.get(url);
    if (existing) return existing;
    const generation = accountGeneration;
    const token = session.token;
    const job = Promise.resolve().then(async () => {
      try {
        const body = content ? { url, content } : { url };
        const title = savedTitleFromLinkText(linkText, url);
        if (title) body.title = title;
        const response = await authenticatedFetch('/api/v1/saved', {
          method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
        });
        const saved = response.ok ? await response.json().catch(() => null) : null;
        if (!requestBelongsToCurrentSession(generation, token)) return false;
        if (!response.ok) throw new Error('Save failed: ' + response.status);
        if (sourceItemId) noteOutboundLink(url, sourceItemId);
        showToast('Saved to Read It Later');
        void refreshSavedNavigation(generation, token);
        if (isSavedView()) void revalidateActiveView({ refreshUnread: false });
        return saved?.url || url;
      } catch (_error) {
        if (requestBelongsToCurrentSession(generation, token)) showToast('Could not save the link. Try again.', 'error');
        return false;
      } finally {
        if (inFlightSaves.get(url) === job) inFlightSaves.delete(url);
      }
    });
    inFlightSaves.set(url, job);
    return job;
  }

  // Counts must come from a request sent after the save. The first save also
  // creates the Read It Later feed, which the subscription list must learn,
  // or its unread count would land in All.
  async function refreshSavedNavigation(generation, token) {
    if (!requestBelongsToCurrentSession(generation, token)) return;
    if (subscriptions.some((subscription) => subscription.sourceType === 'saved')) {
      await refreshUnreadCounts(true);
      return;
    }
    saveActiveViewState();
    await loadSubscriptionsAndUnreadCounts({ forceUnread: true, savedNavigation: true });
  }

  // [{ id, count, at }], newest attempt last. An array, not an object: numeric
  // ids as object keys enumerate in numeric order, which broke oldest-first pruning.
  function readSavedAttempts() {
    try {
      const value = JSON.parse(window.localStorage.getItem(savedAttemptsStorageKey) || '[]');
      return Array.isArray(value) ? value.filter((entry) => entry && typeof entry.id === 'string' && Number.isFinite(entry.count)) : [];
    } catch (_error) { return []; }
  }

  function writeSavedAttempts(attempts) {
    const kept = [...attempts].sort((left, right) => (Number(left.at) || 0) - (Number(right.at) || 0)).slice(-200);
    try { window.localStorage.setItem(savedAttemptsStorageKey, JSON.stringify(kept)); } catch (_error) {}
  }

  function recordSavedAttempt(itemId) {
    const attempts = readSavedAttempts();
    const count = (attempts.find((entry) => entry.id === itemId)?.count || 0) + 1;
    writeSavedAttempts([...attempts.filter((entry) => entry.id !== itemId), { id: itemId, count, at: Date.now() }]);
    return count;
  }

  function forgetSavedAttempts(itemId) {
    const attempts = readSavedAttempts();
    if (!attempts.some((entry) => entry.id === itemId)) return;
    writeSavedAttempts(attempts.filter((entry) => entry.id !== itemId));
  }

  function setLocalExtractionState(itemId, state) {
    for (const cache of [articleCache, articleMetadataCache]) {
      const cached = cache.get(itemId);
      if (cached) cache.set(itemId, { ...cached, extractionState: state });
    }
    const current = articleCache.get(itemId) || articleMetadataCache.get(itemId);
    if (current) loadedItemsById[itemId] = current;
  }

  // null when the saved body can be shown; otherwise why it cannot yet.
  function getSavedExtractionView(itemId) {
    const item = loadedItemsById[itemId];
    if (!isSavedItem(item) || !item.extractionState || item.extractionState === 'done') return null;
    if (savedExtractionJobs.has(itemId)) return 'loading';
    if (item.extractionState === 'failed' || savedExtractionErrors.has(itemId)) return 'failed';
    return 'pending';
  }

  function renderSavedExtractionPanel(itemId, view) {
    const item = loadedItemsById[itemId];
    const visible = Boolean(view) && !isVideoItem(item);
    savedExtractionPanel.classList.toggle('hidden', !visible);
    if (!visible) return;
    const loading = view !== 'failed';
    savedExtractionStatus.textContent = loading ? 'Getting a clean copy of this page…'
      : savedExtractionErrors.get(itemId) || 'Pigeon could not get a clean copy of this page.';
    savedRetryButton.classList.toggle('hidden', loading);
    savedOpenOriginalButton.classList.toggle('hidden', loading);
    savedRetryButton.disabled = isOfflineReading();
  }

  function savedContentFromExtraction(extracted, item) {
    const content = { html: extracted.content, mediaKind: isVideoItem(item) ? 'video' : 'text' };
    if (typeof extracted.text === 'string' && extracted.text) content.text = extracted.text;
    for (const [field, value] of [['title', extracted.title], ['author', extracted.byline], ['published', extracted.published],
      ['image', extracted.image], ['site', extracted.site]]) {
      if (typeof value === 'string' && value.trim()) content[field] = value.trim();
    }
    if (Number.isFinite(extracted.wordCount) && extracted.wordCount > 0) content.wordCount = Math.round(extracted.wordCount);
    return content;
  }

  async function putSavedContent(item, body) {
    const response = await authenticatedFetch('/api/v1/saved/' + encodeURIComponent(item.nativeId || item.id) + '/content', {
      method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    });
    if (!response.ok) { const error = new Error('Saved content upload failed: ' + response.status); error.status = response.status; throw error; }
    return response.json();
  }

  // A link saved without content is fetched through the reader-source proxy and
  // cleaned with Defuddle here, then uploaded. Three failed attempts mark it failed.
  function extractSavedItem(itemId) {
    const existing = savedExtractionJobs.get(itemId);
    if (existing) return existing;
    const item = loadedItemsById[itemId];
    const href = item?.alternate?.[0]?.href;
    if (!item || !href) {
      savedExtractionErrors.set(itemId, 'This saved item has no link to fetch.');
      return Promise.resolve();
    }
    const generation = accountGeneration;
    const token = session.token;
    const current = () => requestBelongsToCurrentSession(generation, token);
    savedExtractionErrors.delete(itemId);
    const job = Promise.resolve().then(async () => {
      let offline = false;
      try {
        if (isOfflineReading() || window.navigator?.onLine === false) { offline = true; throw new Error('Offline'); }
        const [source] = await Promise.all([
          onlineAuthenticatedJson('/api/v1/browser/reader-source?url=' + encodeURIComponent(href)),
          loadDefuddle(),
        ]);
        if (!current()) return;
        const extracted = window.__PIGEON_READING_TOOLS__?.extract(source.html, source.url || href, { withText: true });
        if (!extracted?.content) throw new Error('No readable article content found.');
        const result = await putSavedContent(item, savedContentFromExtraction(extracted, item));
        if (!current()) return;
        if (result?.contentTooLarge || result?.state !== 'done') throw new Error('The cleaned page was too large to store.');
        forgetSavedAttempts(itemId);
        await ensureArticleContent([itemId], { generation, token, refresh: true });
      } catch (error) {
        if (!current()) return;
        if (!offline && error?.name === 'TypeError' && window.navigator?.onLine === false) offline = true;
        savedExtractionErrors.set(itemId, offline ? 'You are offline. Try again when you are back online.'
          : 'Pigeon could not get a clean copy of this page.');
        if (!offline && recordSavedAttempt(itemId) >= MAX_SAVED_EXTRACTION_ATTEMPTS) {
          try {
            const result = await putSavedContent(item, { failed: true });
            if (current() && result?.state === 'failed') { setLocalExtractionState(itemId, 'failed'); forgetSavedAttempts(itemId); }
          } catch (_error) {
            // The next failed attempt reports it again.
          }
        }
      } finally {
        if (savedExtractionJobs.get(itemId) === job) savedExtractionJobs.delete(itemId);
        if (current()) {
          renderArticles();
          if (selectedItemId === itemId) renderReader();
        }
      }
    });
    savedExtractionJobs.set(itemId, job);
    return job;
  }

  // Uses the same collection path as read and star changes, so in-flight
  // pages of the open list stay owned by their own request bookkeeping.
  function forgetRemovedSavedItem(itemId) {
    editorial.forgetSave(loadedItemsById[itemId]?.alternate?.[0]?.href);
    const visible = getVisibleItemIds();
    const index = visible.indexOf(itemId);
    const nextId = index < 0 ? null : visible[index + 1] || visible[index - 1] || null;
    const activeAffected = reconcileArticleCollections(itemId, 'removed', true);
    if (heldReaderArticle?.itemId === itemId) heldReaderArticle = null;
    if (undoArticleMutation?.itemId === itemId) undoArticleMutation = null;
    articleCache.delete(itemId);
    articleMetadataCache.delete(itemId);
    articleStateMutations.delete(itemId);
    delete loadedItemsById[itemId];
    savedExtractionErrors.delete(itemId);
    extractedArticles.delete(itemId);
    forgetSavedAttempts(itemId);
    if (selectedItemId === itemId) {
      selectedItemId = nextId;
      const state = getViewState(activeViewId, false);
      if (state) state.selectedItemId = nextId;
    }
    renderArticles();
    renderReader();
    if (activeAffected) void revalidateActiveView({ refreshUnread: false });
  }

  // Removal is a hard delete by item UUID (reader ids can be reused), sent
  // through the mutation API so a retry is idempotent.
  async function removeSelectedSavedItem() {
    const itemId = selectedItemId;
    const item = loadedItemsById[itemId];
    if (!isSavedItem(item) || pendingSavedRemoval || pendingArticleMutation) return;
    if (isOfflineReading() || window.navigator?.onLine === false) { showToast('Removing needs a connection.', 'error'); return; }
    if (!item.nativeId) { showToast('Could not remove this item. Refresh and try again.', 'error'); return; }
    const request = { itemId, generation: accountGeneration, token: session.token };
    const current = () => pendingSavedRemoval === request && requestBelongsToCurrentSession(request.generation, request.token);
    pendingSavedRemoval = request;
    renderArticleActions();
    try {
      const response = await authenticatedFetch('/api/v1/mutations', {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ mutations: [{ id: crypto.randomUUID(), kind: 'remove_saved', itemIds: [item.nativeId] }] }),
      });
      const payload = response.ok ? await response.json() : null;
      if (!current()) return;
      if (!['applied', 'already_applied'].includes(payload?.results?.[0]?.status)) throw new Error('Removal was not applied');
      pendingSavedRemoval = null;
      forgetRemovedSavedItem(itemId);
      showToast('Removed from Read It Later');
      void refreshUnreadCounts();
    } catch (_error) {
      if (current()) showToast('Could not remove the item. Try again.', 'error');
    } finally {
      if (pendingSavedRemoval === request) pendingSavedRemoval = null;
      if (requestBelongsToCurrentSession(request.generation, request.token)) renderArticleActions();
    }
  }

  // YouTube transcripts: stored ones load from the API; "Get transcript" runs
  // Defuddle's YouTube extractor through the Worker's YouTube proxy, shows the
  // result, and stores it for every client. YouTube may refuse the Worker's
  // addresses, so failure is an expected, clean outcome (the iPhone app fetches
  // from the phone instead). Every wait is bounded: no endless spinner.
  const TRANSCRIPT_FAILURE_MESSAGE = "Couldn't get the transcript here, try from the iPhone app";
  const TRANSCRIPT_FETCH_TIMEOUT_MS = 25000;
  const TRANSCRIPT_API_TIMEOUT_MS = 10000;
  const transcriptStates = new Map();
  let transcriptView = null;
  let transcriptItemKey = null;
  let transcriptFetchAbort = null;

  function transcriptKeyFor(item) { return item ? String(item.nativeId || item.id || '') : ''; }

  function transcriptRequestInit(init) {
    const timeout = typeof AbortSignal !== 'undefined' && typeof AbortSignal.timeout === 'function' ? { signal: AbortSignal.timeout(TRANSCRIPT_API_TIMEOUT_MS) } : {};
    return { ...init, ...timeout };
  }

  function transcriptApiPath(key) { return '/api/v1/items/' + encodeURIComponent(key) + '/transcript'; }

  async function getStoredTranscript(key) {
    const response = await authenticatedFetch(transcriptApiPath(key), transcriptRequestInit({}));
    if (response.status === 404) return null;
    if (!response.ok) throw new Error('Transcript request failed: ' + response.status);
    const transcript = (await response.json())?.transcript;
    return transcript && transcript.version === 1 && Array.isArray(transcript.segments) && transcript.segments.length > 0 ? transcript : null;
  }

  async function storeTranscript(key, transcript) {
    const response = await authenticatedFetch(transcriptApiPath(key), transcriptRequestInit({
      method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(transcript),
    }));
    if (!response.ok) throw new Error('Transcript upload failed: ' + response.status);
  }

  function markItemHasTranscript(key) {
    for (const cache of [loadedItemsById, articleCache, articleMetadataCache]) {
      const values = cache instanceof Map ? cache.values() : Object.values(cache);
      for (const entry of values) if (entry && transcriptKeyFor(entry) === key) entry.hasTranscript = true;
    }
  }

  // Fetches only when asked to (the button); otherwise just reads a stored copy.
  // States: checking (reading a stored copy), loading (the button's fetch),
  // ready, failed (the fetch failed: message plus button), idle (no stored copy
  // could be read: button only). failed and idle are terminal: nothing reloads
  // on its own, only the button starts again.
  function loadTranscript(item, fetchIfMissing) {
    const key = transcriptKeyFor(item);
    const existing = transcriptStates.get(key);
    const restartable = !existing || existing.status === 'failed' || existing.status === 'idle' || (existing.status === 'checking' && fetchIfMissing);
    if (!restartable) return existing.job;
    const videoId = client.extractYouTubeVideoId(item?.alternate?.[0]?.href);
    const generation = accountGeneration;
    const token = session.token;
    const state = { status: fetchIfMissing ? 'loading' : 'checking', transcript: null, job: null };
    const current = () => requestBelongsToCurrentSession(generation, token) && transcriptStates.get(key) === state;
    transcriptStates.delete(key);
    transcriptStates.set(key, state);
    while (transcriptStates.size > 20) transcriptStates.delete(transcriptStates.keys().next().value);
    state.job = (async () => {
      try {
        const stored = await getStoredTranscript(key);
        if (!current()) return;
        if (stored) { state.status = 'ready'; state.transcript = stored; markItemHasTranscript(key); return; }
        if (!fetchIfMissing) { state.status = 'idle'; return; }
        const tools = window.PigeonTranscript;
        if (!videoId || !tools) throw new Error('Transcripts are unavailable here');
        await loadDefuddle();
        if (!current()) return;
        // One Defuddle run at a time: a new run (or logging out) aborts the previous one's requests.
        if (transcriptFetchAbort) transcriptFetchAbort.abort();
        const abort = new AbortController();
        transcriptFetchAbort = abort;
        let transcript;
        try {
          transcript = await tools.fetchYouTubeTranscript({
            Defuddle: window.Defuddle, doc: document, videoId, signal: abort.signal,
            fetch: tools.createYouTubeProxyFetch(authenticatedFetch), timeoutMs: TRANSCRIPT_FETCH_TIMEOUT_MS,
          });
        } finally {
          if (transcriptFetchAbort === abort) transcriptFetchAbort = null;
        }
        if (!current()) return;
        state.status = 'ready';
        state.transcript = transcript;
        // Shown now; stored in the background. A failed upload only means the next visit fetches again.
        void storeTranscript(key, transcript).then(() => { if (current()) markItemHasTranscript(key); }).catch(() => {});
      } catch (_error) {
        if (!current()) return;
        state.status = fetchIfMissing ? 'failed' : 'idle';
      } finally {
        if (requestBelongsToCurrentSession(generation, token) && transcriptItemKey === key) {
          const selected = loadedItemsById[selectedItemId];
          if (selected && transcriptKeyFor(selected) === key) renderTranscriptPanel(selected);
        }
      }
    })();
    return state.job;
  }

  function destroyTranscriptView() {
    if (transcriptView) transcriptView.view.destroy();
    transcriptView = null;
  }

  function hideTranscript() {
    destroyTranscriptView();
    transcriptItemKey = null;
    if (!transcriptButton || !transcriptStatus || !transcriptPanel) return;
    transcriptButton.hidden = true;
    transcriptStatus.textContent = '';
    transcriptPanel.classList.add('hidden');
  }

  function renderTranscriptPanel(item) {
    const tools = window.PigeonTranscript;
    const key = transcriptKeyFor(item);
    if (!tools || !transcriptButton || !transcriptStatus || !transcriptPanel || !key || !client.extractYouTubeVideoId(item?.alternate?.[0]?.href)) {
      hideTranscript();
      return;
    }
    if (transcriptItemKey !== key) { destroyTranscriptView(); transcriptItemKey = key; }
    if (!transcriptStates.has(key) && item.hasTranscript) void loadTranscript(item, false);
    const state = transcriptStates.get(key);
    const status = state ? state.status : 'idle';
    transcriptButton.hidden = status === 'ready' || status === 'checking';
    transcriptButton.disabled = status === 'loading';
    transcriptButton.setAttribute('aria-busy', status === 'loading' ? 'true' : 'false');
    transcriptStatus.textContent = status === 'loading' ? 'Getting the transcript…' : status === 'checking' ? 'Loading the transcript…'
      : status === 'failed' ? TRANSCRIPT_FAILURE_MESSAGE : '';
    if (status !== 'ready') { destroyTranscriptView(); transcriptPanel.classList.add('hidden'); return; }
    transcriptPanel.classList.remove('hidden');
    if (transcriptView && transcriptView.key === key) return;
    destroyTranscriptView();
    transcriptView = { key, view: tools.createTranscriptView({
      doc: document, win: window, container: transcriptPanel, transcript: state.transcript,
      getPlayerWindow: () => readerPlayerContainer.children[0]?.contentWindow || null,
    }) };
  }

  transcriptButton?.addEventListener('click', () => {
    const item = loadedItemsById[selectedItemId];
    if (!item) return;
    void loadTranscript(item, true);
    renderTranscriptPanel(item);
  });

  function clearYouTubePlayer() {
    hideTranscript();
    activeYouTubeVideoId = null;
    if (!readerPlayerShell || !readerPlayerContainer || !readerPlayerFallback) {
      return;
    }

    readerPlayerContainer.replaceChildren();
    readerPlayerFallback.setAttribute('href', '');
    readerPlayerShell.classList.add('hidden');
  }

  function renderYouTubePlayer(originalUrl, title) {
    if (!readerPlayerShell || !readerPlayerContainer || !readerPlayerFallback) {
      return;
    }

    const embedUrl = client.createYouTubeEmbedUrl(originalUrl, window.location?.origin);
    if (!embedUrl) {
      clearYouTubePlayer();
      return;
    }

    const videoId = client.extractYouTubeVideoId(originalUrl);
    if (!videoId) {
      clearYouTubePlayer();
      return;
    }

    if (activeYouTubeVideoId === videoId) {
      readerPlayerFallback.setAttribute('href', originalUrl);
      readerPlayerShell.classList.remove('hidden');
      return;
    }

    const playerFrame = createNode('iframe', {
      classNames: ['reader-player-frame'],
      attributes: {
        src: embedUrl,
        'data-youtube-video-id': videoId,
        title: title ? 'YouTube video: ' + title : 'YouTube video player',
        allow: 'accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share',
        referrerpolicy: 'strict-origin-when-cross-origin',
        allowfullscreen: '',
      },
    });
    readerPlayerContainer.replaceChildren(playerFrame);
    activeYouTubeVideoId = videoId;
    readerPlayerFallback.setAttribute('href', originalUrl);
    readerPlayerShell.classList.remove('hidden');
  }

  function handleReaderFrameLoad() {
    attachFrameNavigationListener();
    readyReaderItemId = renderedReaderItemId;
    restoredReaderScrollTop = null;
    if (pendingReaderFrameScrollTop !== null) {
      const scrollTop = pendingReaderFrameScrollTop;
      pendingReaderFrameScrollTop = null;
      try {
        const frameWindow = readerFrame.contentWindow;
        const frameDocument = readerFrame.contentDocument;
        if (frameWindow && typeof frameWindow.scrollTo === 'function') {
          frameWindow.scrollTo(0, scrollTop);
        }
        if (frameDocument && frameDocument.documentElement) {
          frameDocument.documentElement.scrollTop = scrollTop;
        }
        if (frameDocument && frameDocument.body) {
          frameDocument.body.scrollTop = scrollTop;
        }
        readerFrameScrollTop = scrollTop;
        if (scrollTop > 0) restoredReaderScrollTop = readReaderFrameScrollTop();
      } catch (_error) {
        // The frame may be unavailable while navigating to the refreshed article.
      }
    }
    if(pendingReaderPosition?.id===renderedReaderItemId) {
      const fraction=pendingReaderPosition.fraction;pendingReaderPosition=null;
      const height=Math.max(readerFrame.contentDocument?.documentElement?.scrollHeight||0,readerFrame.contentDocument?.body?.scrollHeight||0);
      const viewport=readerFrame.contentWindow?.innerHeight||readerFrame.contentDocument?.documentElement?.clientHeight||0;const top=Math.max(0,height-viewport)*fraction;
      if(readerFrame.contentDocument?.documentElement)readerFrame.contentDocument.documentElement.scrollTop=top;
      if(readerFrame.contentDocument?.body)readerFrame.contentDocument.body.scrollTop=top;
      readerFrame.contentWindow?.scrollTo?.(0,top);readerFrameScrollTop=top;if(top>0)restoredReaderScrollTop=readReaderFrameScrollTop();
    }
    maybeAutoMarkRead();
  }

  function readReaderFrameScrollTop() {
    const candidates = [];
    try {
      const frameWindow = readerFrame.contentWindow;
      const frameDocument = readerFrame.contentDocument;
      if (frameWindow && typeof frameWindow.scrollY === 'number') {
        candidates.push(frameWindow.scrollY);
      }
      if (frameDocument && frameDocument.documentElement && typeof frameDocument.documentElement.scrollTop === 'number') {
        candidates.push(frameDocument.documentElement.scrollTop);
      }
      if (frameDocument && frameDocument.body && typeof frameDocument.body.scrollTop === 'number') {
        candidates.push(frameDocument.body.scrollTop);
      }
    } catch (_error) {
      // The frame may be navigating or unavailable while the reader changes articles.
    }

    if (candidates.length > 0) {
      return candidates.reduce((maximum, value) => (Number.isFinite(value) ? Math.max(maximum, value) : maximum), 0);
    }
    return readerFrameScrollTop;
  }

  function renderReaderFrame(itemId, documentHtml, preparedReading = false) {
    // Any other document in the frame invalidates the prepared reading view, so revisiting the article rebuilds it.
    if (!preparedReading) preparedReaderKey = '';
    // Prepared views carry the full reading CSS; give every other frame document the reading typeface.
    if (!preparedReading && readingPreferences && typeof readingTools?.frameFontCSS === 'function') { const fontCSS = readingTools.frameFontCSS(readingPreferences); documentHtml = documentHtml.replace('</style>', () => fontCSS + '</style>'); }
    // Anything other than the article whose position was applied (another article, nothing, or the
    // placeholder of one not yet restored) means the next prepared render restores again. The
    // prepared path marks its article before calling this, so that render leaves the mark alone.
    if (readerPositionAppliedFor !== itemId) readerPositionAppliedFor = null;
    const shouldReplace = renderedReaderItemId !== itemId || readerFrame.srcdoc !== documentHtml;
    if (!shouldReplace) {
      return;
    }

    const shouldPreserveScroll = renderedReaderItemId === itemId && Boolean(readerFrame.srcdoc);
    const preservedScrollTop = shouldPreserveScroll ? readReaderFrameScrollTop() : 0;
    pendingReaderFrameScrollTop = shouldPreserveScroll ? preservedScrollTop : null;
    renderedReaderItemId = itemId;
    readyReaderItemId = null;
    readerFrameScrollTop = preservedScrollTop;
    readerFrame.srcdoc = documentHtml;
  }

  async function preparePreviewImage(image,url) {
    const generation=accountGeneration,token=session.token;const current=()=>requestBelongsToCurrentSession(generation,token)&&readingPreferences?.imagePolicy==='proxy';
    try {
      let promise=previewImages.get(url);
      if(!promise) {promise=(async()=>{
        const escaped=url.replaceAll('&','&amp;').replaceAll('"','&quot;').replaceAll('<','&lt;');
        const result=await readingTools.applyImagePolicy('<img src="'+escaped+'">',{policy:'proxy',authenticatedFetch,registerObjectURL:value=>readingObjectURLs.add(value),isCurrent:current});
        const match=result.html.match(/\\ssrc="(blob:[^"]+)"/);return match?.[1]||'';
      })();previewImages.set(url,promise);while(previewImages.size>500){const old=[...previewImages.keys()].find(source=>!visiblePreviewSources.has(source));if(!old)break;const evicted=previewImages.get(old);previewImages.delete(old);void evicted.then(src=>{if(src){URL.revokeObjectURL(src);readingObjectURLs.delete(src);}}).catch(()=>{});}}
      const src=await promise;if(!current())return null;if(src)image.setAttribute('src',src);return Boolean(src);
    }catch(_) {if(!current())return null;image.setAttribute('alt','Image unavailable through private proxy');return false;}
  }
  function zoomReadingImage(event) {
    if(event.target?.tagName?.toLowerCase()!=='img')return;
    // A picture button, badge or logo inside a link is only a link.
    if(client.linkedImageActsAsLink(event.target))return;
    const src=event.target.getAttribute('src');if(!src)return;
    if(readingPreferences?.imagePolicy==='ask'&&consentItemId!==selectedItemId)return;
    if(readingPreferences?.imagePolicy==='proxy'&&!src.startsWith('blob:')&&!src.startsWith('data:image/'))return;
    zoomImage.setAttribute('src',src);zoomImage.setAttribute('alt',event.target.getAttribute('alt')||'Article image');
    zoomPanel.classList.remove('hidden');document.getElementById('close-image-zoom').focus();
  }
  async function sha256Hex(value) {
    const digest=await crypto.subtle.digest('SHA-256',new TextEncoder().encode(value));
    return [...new Uint8Array(digest)].map(byte=>byte.toString(16).padStart(2,'0')).join('');
  }
  async function loadReadingIdentity() {
    if (readingAccountHash || !session.token) return;
    if (readingIdentityPromise) return readingIdentityPromise;
    const generation=accountGeneration, token=session.token, knownHash=session.accountHash;
    const promise=(async()=>{
      const hash=knownHash||await sha256Hex(token);
      if (!requestBelongsToCurrentSession(generation,token)) return;
      readingAccountHash=hash;
      try { const data=JSON.parse(window.localStorage.getItem('pigeon.browser.reading-account.'+readingAccountHash)||'null');
        if(data && typeof data.modes==='object' && typeof data.positions==='object') readingData=data;
      } catch(_) {}
      if (readingPreferences) {
        localReadingSettings = { preferences: readingPreferences, policy: autoReadPolicy, time: showReadingTime };
        sharedReader = (${createBrowserReaderState.toString()})({
          account: hash, get storage() { return window.localStorage; },
          active: () => requestBelongsToCurrentSession(generation,token),
          online: () => window.navigator?.onLine !== false,
          exchange: body => onlineAuthenticatedJson('/api/v1/reader-state', {
            method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
          }),
          apply: applySharedReadingSettings,
          storageError() { readingPreferenceStatus.textContent = 'Reader changes could not be saved on this device.'; },
        });
        void sharedReader.sync();
      }
    })(); readingIdentityPromise=promise;
    try {await promise;} finally {if(readingIdentityPromise===promise)readingIdentityPromise=null;}
  }
  function persistReadingData() {
    if(!readingAccountHash)return;
    try {window.localStorage.setItem('pigeon.browser.reading-account.'+readingAccountHash,JSON.stringify(readingData));} catch(_) {readingStatus.textContent='Reading position could not be saved in this browser.';}
  }
  function readingFeedId(item) {return item?.origin?.streamId || item?.origin?.title || 'unknown';}
  function queueReaderEdit(key, value) {
    if (!sharedReader) return;
    sharedReader.edit(key, value);
    clearTimeout(readerSyncTimer);
    readerSyncTimer = setTimeout(() => { void sharedReader?.sync(); }, 800);
  }
  function applySharedReadingSettings(settings) {
    let changed = false;
    if (settings.markRead && autoReadPolicy !== settings.markRead) {
      autoReadSelect.value = autoReadPolicy = normalizeAutoReadPolicy(settings.markRead);
      autoReadAttempt = '';
      passedOverStories.clear();
      readerOpenedItemIds.clear();
    }
    if (typeof settings.showReadingTime === 'boolean' && showReadingTime !== settings.showReadingTime) {
      showReadingTimeCheckbox.checked = showReadingTime = settings.showReadingTime;
      changed = true;
    }
    for (const key of sharedReadingFields) {
      const value = settings[key];
      if (value === undefined || value === readingPreferences[key]) continue;
      if ((key === 'font' && value === 'bookerly') || (key === 'theme' && value === 'dark-gray')) continue;
      const input = document.getElementById('reading-' + key);
      // Preserve an unsaved change in an open settings form.
      if (input.value === String(readingPreferences[key])) input.value = String(value);
      readingPreferences = { ...readingPreferences, [key]: value };
      changed = true;
    }
    if (changed) {
      applyReaderMeasure();
      if (selectedItemId) { renderArticles(); renderReader(); }
    }
  }
  function saveReadingPosition() {
    if(!readingAccountHash || readyReaderItemId!==selectedItemId || !selectedItemId)return;
    const id=selectedItemId,generation=accountGeneration,token=session.token;
    const height=Math.max(readerFrame.contentDocument?.documentElement?.scrollHeight||0,readerFrame.contentDocument?.body?.scrollHeight||0);
    const viewport=readerFrame.contentWindow?.innerHeight||readerFrame.contentDocument?.documentElement?.clientHeight||0;
    if (!viewport || height <= viewport || restoredReaderScrollTop !== null || readerModeSelect.value === 'website') return;
    const value=Math.min(1,Math.max(0,readReaderFrameScrollTop()/Math.max(1,height-viewport)));
    const nativeId = loadedItemsById[id]?.nativeId;
    if (nativeId) {
      readingData.positionItems ??= {};
      readingData.positionItems[id] = nativeId;
      const key = 'position:' + nativeId;
      const previous = sharedReader?.value(key);
      if (previous === undefined || value === 0 || value === 1 || Math.abs(previous - value) >= 0.01) {
        queueReaderEdit(key, value);
      }
    }
    delete readingData.positions[id];readingData.positions[id]=value;
    if(offlineLibrary)void offlineLibrary.savePosition(id,value).catch(()=>{});
    while (Object.keys(readingData.positions).length > 500) {
      const oldest = Object.keys(readingData.positions)[0];
      delete readingData.positions[oldest];
      if (readingData.positionItems) delete readingData.positionItems[oldest];
    }
    if(positionSaveTimer)clearTimeout(positionSaveTimer);
    positionSaveTimer=setTimeout(()=>{positionSaveTimer=null;if(!requestBelongsToCurrentSession(generation,token))return;
      persistReadingData();
    },250);
  }
  function readerSourceNoteText(item) {
    const activeView = getActiveView();
    return [
      activeView && activeView.kind === 'folder' ? activeView.title : '',
      formatTimestamp(item.published),
      showReadingTime ? client.formatReadingLength(item) : '',
    ].filter(Boolean).join(' · ');
  }

  // Snippet-only feeds store a short count; tell the server the real length
  // once per item per visit. Best effort: a failed report is simply dropped.
  function reportExtractedWordCount(item,selectionId,wordCount) {
    if(!item||reportedWordCounts.has(item.id)||!client.shouldReportWordCount(item.wordCount??item.estimatedWordCount,wordCount,item.mediaKind))return;
    reportedWordCounts.add(item.id);
    for(const key of new Set([item.id,selectionId]))for(const cached of [loadedItemsById[key],articleCache.get(key),articleMetadataCache.get(key)]) if(cached) cached.wordCount=wordCount;
    item.wordCount=wordCount;
    if(selectedItemId===selectionId&&isClientLengthFilterActive()&&!client.matchesArticleTimeBox(item,articleKindFilter,articleLengthFilter)){
      heldReaderArticle={itemId:selectionId,viewId:activeViewId,queryKey:getViewQueryKey(activeViewId)};
    }
    renderArticles();
    if(selectedItemId===selectionId) readerSourceNote.textContent=readerSourceNoteText(item);
    void authenticatedFetch('/api/v1/mutations',{method:'POST',headers:{'Content-Type':'application/json'},
      body:JSON.stringify({mutations:[{id:crypto.randomUUID(),kind:'set_word_count',itemIds:[item.id],wordCount}]})}).catch(()=>{});
  }

  async function prepareReadingFrame(item,href) {
    const id=selectedItemId,generation=accountGeneration,token=session.token;
    await loadReadingIdentity();
    if(!requestBelongsToCurrentSession(generation,token)||id!==selectedItemId)return;
    const mode=readingData.modes[readingFeedId(item)]||'newsletter';readerModeSelect.value=mode;
    const original=item.content?.content || item.summary?.content || '';
    const key=JSON.stringify([generation,id,mode,readingPreferences,consentItemId===id,original]);
    if(preparedReaderKey===key)return;
    preparedReaderKey=key; const request=++readingRenderRequest;
    const preparedObjectURLs=new Set();
    const current=()=>request===readingRenderRequest&&id===selectedItemId&&requestBelongsToCurrentSession(generation,token);
    readingStatus.textContent=mode==='reader'?'Extracting reader view…':mode==='website'?'Website view: open the original in a new tab. Some sites block embedded readers.':'';
    loadImagesButton.hidden=true;
    let html=original,baseURL=href;let message='';
    try {
      if(mode==='reader') {
        if(!href)throw new Error('No original website URL is available.');
        let extracted=extractedArticles.get(id);
        if(!extracted) {const [source]=await Promise.all([authenticatedJson('/api/v1/browser/reader-source?url='+encodeURIComponent(href)),loadDefuddle()]);if(!current())return;
          extracted=window.__PIGEON_READING_TOOLS__?.extract(source.html,source.url);if(!extracted?.content)throw new Error('Reader extraction unavailable.');
          if(extracted.extractor!=='readability'||window.__PIGEON_READING_TOOLS__?.hasDefuddle?.())extractedArticles.set(id,extracted);while(extractedArticles.size>20)extractedArticles.delete(extractedArticles.keys().next().value);}
        html=extracted.content;baseURL=extracted.url;message='Reader view extracted from the original website.';
        reportExtractedWordCount(item,id,extracted.wordCount);
      } else if(mode==='website') html='<p>Open this story on its website using Open original. The website opens in a separate tab.</p>';
    } catch(error) {if(!current())return;message='Reader extraction unavailable. Showing the newsletter body; try again or open the original.';}
    try {
      const result=await readingTools.applyImagePolicy(html,{policy:readingPreferences.imagePolicy,loadOnce:consentItemId===id,baseURL,
        authenticatedFetch,registerObjectURL:url=>{readingObjectURLs.add(url);preparedObjectURLs.add(url);},isCurrent:current});
      if(!current()){for(const url of preparedObjectURLs){URL.revokeObjectURL(url);readingObjectURLs.delete(url);}return;}
      let documentHtml=client.createArticleFrameDocument(result.html,getReaderFrameTheme());
      documentHtml=documentHtml.replace('</style>','\\n'+readingTools.frameCSS(readingPreferences)+'body{background:transparent;color:inherit}body>article{max-width:100%}</style>');
      if(readerPositionAppliedFor!==id) {
        readerPositionAppliedFor=id;
        const savedItem = readingData.positionItems?.[id];
        const local = !savedItem || savedItem === item.nativeId ? readingData.positions[id] : undefined;
        const fraction=Number(sharedReader?.value('position:' + item.nativeId) ?? local);
        if(Number.isFinite(fraction)&&fraction>0) pendingReaderPosition={id,fraction};
      }
      renderReaderFrame(id,documentHtml,true); attachFrameNavigationListener();
      if(frameObjectURLs.has(zoomImage.getAttribute('src'))){zoomPanel.classList.add('hidden');zoomImage.setAttribute('src','');}
      for(const url of frameObjectURLs){URL.revokeObjectURL(url);readingObjectURLs.delete(url);}frameObjectURLs=preparedObjectURLs;
      readingStatus.textContent=[message,result.blockedCount ? result.blockedCount+' images hidden ('+[...new Set(result.images.filter(image=>!image.loaded).map(image=>image.reason||'unavailable'))].join(', ')+').' : ''].filter(Boolean).join(' ');
      loadImagesButton.hidden=readingPreferences.imagePolicy!=='ask'||!result.blockedCount;
    } catch(error) {for(const url of preparedObjectURLs){URL.revokeObjectURL(url);readingObjectURLs.delete(url);}if(current()){preparedReaderKey='';readingStatus.textContent='Could not prepare this reading view. Retry with Refresh view.';renderReaderFrame(id,client.createArticleFrameDocument('<p>Reading view unavailable.</p>',theme));}}
  }
  let pendingReaderPosition=null;
  readerModeSelect.addEventListener('change',async()=>{
    // Read the choice before awaiting: a render in flight resets the select to the stored mode.
    const requested=readerModeSelect.value;
    const id=selectedItemId,generation=accountGeneration;await loadReadingIdentity();if(id!==selectedItemId||generation!==accountGeneration)return;
    const mode=['newsletter','reader','website'].includes(requested)?requested:'newsletter';
    readingData.modes[readingFeedId(loadedItemsById[id])]=mode;persistReadingData();preparedReaderKey='';renderReader();
  });
  loadImagesButton.addEventListener('click',()=>{consentItemId=selectedItemId;preparedReaderKey='';renderReader();});
  function closeImageZoom(){zoomPanel.classList.add('hidden');zoomImage.setAttribute('src','');}
  document.getElementById('close-image-zoom').addEventListener('click',closeImageZoom);
  document.getElementById('share-article-button').addEventListener('click',async()=>{
    const item=loadedItemsById[selectedItemId],url=item?.alternate?.[0]?.href,id=selectedItemId,generation=accountGeneration;if(!url)return;
    try {if(window.navigator?.share)await window.navigator.share({title:item.title,url});else if(window.navigator?.clipboard)await window.navigator.clipboard.writeText(url);else throw new Error();
      if(id===selectedItemId&&generation===accountGeneration)readingStatus.textContent='Article link shared or copied.';
    }catch(error){if(id===selectedItemId&&generation===accountGeneration)readingStatus.textContent='Sharing unavailable. Use Open original to copy the website address.';}
  });
  const readingFields=['theme','font','fontSize','lineHeight','width','margins','density','imagePolicy'];
  const sharedReadingFields = ['theme','font','fontSize','lineHeight','width','margins'];
  if(readingPreferences) {
    for(const key of readingFields)document.getElementById('reading-'+key).value=String(readingPreferences[key]);
    for(const key of ['next','previous','read','star'])document.getElementById('shortcut-'+key).value=readingPreferences.shortcuts[key];
  }
  document.getElementById('reading-settings-form').addEventListener('submit',event=>{
    event.preventDefault();if(!readingTools)return;
    const next={shortcuts:{}};for(const key of readingFields)next[key]=document.getElementById('reading-'+key).value;
    for(const key of ['next','previous','read','star'])next.shortcuts[key]=document.getElementById('shortcut-'+key).value;
    try {
      const previousPolicy = readingPreferences.imagePolicy;
      const local = { ...next };
      const edited = sharedReadingFields.filter(key => String(readingPreferences[key]) !== String(next[key]));
      // Remote values are an account overlay. Saving an unrelated local
      // shortcut must not write that overlay into another account's defaults.
      if (localReadingSettings) for (const key of sharedReadingFields) {
        if (!edited.includes(key)) local[key] = localReadingSettings.preferences[key];
      }
      const saved = readingTools.savePreferences(local,window.localStorage);
      if (localReadingSettings) localReadingSettings.preferences = saved;
      const effective = { ...saved };
      for (const key of sharedReadingFields) {
        if (!edited.includes(key)) effective[key] = readingPreferences[key];
        else queueReaderEdit(key, saved[key]);
      }
      readingPreferences = effective;
      preparedReaderKey='';applyReaderMeasure();
      if(previousPolicy!==readingPreferences.imagePolicy){for(const promise of previewImages.values())void promise.then(src=>{if(src){URL.revokeObjectURL(src);readingObjectURLs.delete(src);}}).catch(()=>{});previewImages.clear();consentItemId=null;zoomPanel.classList.add('hidden');zoomImage.setAttribute('src','');renderReaderFrame(null,client.createArticleFrameDocument('<p>Preparing private reading view…</p>',theme));}
      renderArticles();renderReader();document.getElementById('reading-settings-status').textContent='Reading settings saved.';
      markUnreadButton.setAttribute('aria-keyshortcuts',readingPreferences.shortcuts.read);starArticleButton.setAttribute('aria-keyshortcuts',readingPreferences.shortcuts.star);
    }catch(error){document.getElementById('reading-settings-status').textContent=error.message;}
  });

  function renderReader() {
    renderArticleActions();
    const current = loadedItemsById[selectedItemId];
    readerCopy.setAttribute('data-reading-theme', readingPreferences?.theme === 'sepia' ? 'sepia' : getReaderFrameTheme());
    editorial.reader(current?.nativeId && !isOfflineReading() && isReaderPaneOnScreen() ? current : undefined);
    setReaderEmpty(!selectedItemId);
    readerCoverage.textContent = '';
    const discovery = activeViewId === 'for-you' && recommendationDetails.get(selectedItemId)?.discovery;
    readerCoverage.classList.toggle('hidden', !discovery?.coverage?.length);
    if (discovery?.coverage?.length) {
      readerCoverage.textContent = 'Also covered by ';
      discovery.coverage.forEach((story, index) => {
        if (index) readerCoverage.appendChild(document.createTextNode(', '));
        let url;
        try { url = new URL(story.url); } catch (_) {}
        if (!url || !['http:', 'https:'].includes(url.protocol) || url.username || url.password) {
          readerCoverage.appendChild(document.createTextNode(story.source));
          return;
        }
        const link = document.createElement('a');
        link.textContent = story.source;
        link.href = url.href;
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
        readerCoverage.appendChild(link);
      });
    }
    savedExtractionPanel.classList.add('hidden');
    if (!selectedItemId) {
      readerSourceLabel.textContent = '';
      readerSourceNote.textContent = '';
      openOriginalButton.disabled = true;
      openOriginalButton.setAttribute('data-href', '');
      readerTitle.textContent = 'Select an article';
      readerMeta.textContent = '';
      renderReaderFrame(null, client.createArticleFrameDocument('', theme));
      clearYouTubePlayer();
      return;
    }

    const item = loadedItemsById[selectedItemId];
    if (!item) {
      readerSourceLabel.textContent = '';
      readerSourceNote.textContent = '';
      openOriginalButton.disabled = true;
      openOriginalButton.setAttribute('data-href', '');
      readerTitle.textContent = 'Loading article…';
      readerMeta.textContent = '';
      renderReaderFrame(
        selectedItemId,
        client.createArticleFrameDocument('<p class="pigeon-empty">Loading article content…</p>', theme),
      );
      clearYouTubePlayer();
      return;
    }

    const hasFullArticle = articleCache.has(selectedItemId);

    const articleHref = editorial.http(item.alternate?.[0]?.href);
    const activeView = getActiveView();
    const sourceTitle = item.origin && item.origin.title ? item.origin.title : 'Source';

    readerSourceLabel.textContent = sourceTitle;
    readerSourceNote.textContent = readerSourceNoteText(item);
    openOriginalButton.disabled = !articleHref;
    openOriginalButton.setAttribute('data-href', articleHref);
    readerTitle.textContent = item.title || 'Untitled article';
    if (item.isPaywalled) readerTitle.appendChild(createNode('span', {
      classNames: ['article-paywall'], text: 'Paywall', attributes: { title: 'Teaser only: the full article is behind a paywall' },
    }));
    const savedArticle = isSavedItem(item);
    if (savedArticle) readerSourceLabel.textContent = client.savedSourceLabel(item) || sourceTitle;
    readerMeta.textContent = [item.author && item.author !== sourceTitle && item.author !== readerSourceLabel.textContent ? item.author : '']
      .filter(Boolean)
      .join(' · ');
    if (!hasFullArticle) {
      readerMeta.textContent = [readerMeta.textContent, 'Loading article content…'].filter(Boolean).join(' · ');
    }
    if (!readingPreferences || readingPreferences.imagePolicy === 'load') { renderYouTubePlayer(articleHref, item.title || ''); renderTranscriptPanel(item); } else clearYouTubePlayer();
    if (savedArticle && hasFullArticle && getSavedExtractionView(selectedItemId) === 'pending') void extractSavedItem(selectedItemId);
    const savedExtraction = hasFullArticle ? getSavedExtractionView(selectedItemId) : null;
    if (savedExtraction) {
      // A saved link without a clean copy yet: never show the bare placeholder body.
      renderSavedExtractionPanel(selectedItemId, savedExtraction);
      const body = isVideoItem(item) ? item.content?.content || ''
        : '<p class="pigeon-empty">' + (savedExtraction === 'failed' ? 'Open the original to read this page.' : 'Getting the article…') + '</p>';
      renderReaderFrame(selectedItemId, client.createArticleFrameDocument(body, theme));
      attachFrameNavigationListener();
      return;
    }
    if (readingTools && hasFullArticle) {void prepareReadingFrame(item,articleHref); return;}
    renderReaderFrame(
      selectedItemId,
      client.createArticleFrameDocument(
        hasFullArticle && item.content && item.content.content
          ? item.content.content
          : hasFullArticle
            ? ''
            : '<p class="pigeon-empty">Loading article content…</p>',
        theme,
      ),
    );
    attachFrameNavigationListener();
    maybeAutoMarkRead();
  }

  async function loadStatus() {
    const requestId = startStatusRequest();
    const requestGeneration = accountGeneration;
    const requestToken = session.token;
    settingsContent.textContent = 'Loading status…';
    try {
      const status = await authenticatedJson('/app/status');
      if (requestId !== activeStatusRequestId || session.token !== requestToken || session.status !== 'authenticated') {
        return;
      }

      statusLoaded = true;
      const definitionList = createNode('dl');
      const appendStatusRow = (label, value) => {
        definitionList.appendChild(createNode('dt', { text: label }));
        definitionList.appendChild(createNode('dd', { text: value == null || value === '' ? 'Unknown' : String(value) }));
      };

      appendStatusRow('Configured BASE_URL', status.configuredBaseUrl);
      appendStatusRow('Current origin', status.currentOrigin);
      appendStatusRow('Health URL', status.healthUrl);
      appendStatusRow('Schema version', status.schemaVersion);
      appendStatusRow('Active feeds', status.feeds.activeCount);
      appendStatusRow('Email feeds', status.feeds.emailCount);
      appendStatusRow('RSS feeds', status.feeds.rssCount);
      appendStatusRow('Failing RSS feed count', status.feeds.failingRssCount);
      appendStatusRow('Total items', status.items.totalCount);
      appendStatusRow('Unread items', status.items.unreadCount);
      appendStatusRow('Starred items', status.items.starredCount);
      appendStatusRow('Newest item', status.items.newestAt);
      appendStatusRow('Newest email item', status.items.newestEmailAt);
      appendStatusRow('Newest RSS item', status.items.newestRssAt);
      appendStatusRow('Latest RSS fetch', status.rss.latestFetchAttemptAt);
      appendStatusRow(
        'Failing RSS feeds',
        status.feeds.failing.length > 0
          ? status.feeds.failing.map((feed) => feed.title + ': ' + feed.error).join(' | ')
          : 'None',
      );

      const settingsBody = createNode('div');
      settingsBody.appendChild(definitionList);
      if (status.syncHealth) {
        const syncHealth = createNode('section', {
          classNames: ['sync-health'],
          attributes: { 'aria-labelledby': 'sync-health-title' },
        });
        syncHealth.appendChild(createNode('h3', {
          text: 'Sync Health',
          attributes: { id: 'sync-health-title' },
        }));
        syncHealth.appendChild(createNode('p', {
          text:
            String(status.syncHealth.healthyCount) + ' healthy · ' +
            String(status.syncHealth.dueCount) + ' due · ' +
            String(status.syncHealth.backedOffCount) + ' backing off',
        }));

        for (const feed of status.syncHealth.feeds || []) {
          const card = createNode('article', { classNames: ['sync-feed'] });
          card.appendChild(createNode('strong', { text: feed.title || feed.feedKey }));
          card.appendChild(createNode('p', {
            text: [feed.host, String(feed.state || '').replaceAll('_', ' '), feed.lastSuccessAt ? 'Last success ' + feed.lastSuccessAt : 'No successful refresh yet']
              .filter(Boolean)
              .join(' · '),
          }));
          if (feed.error) {
            card.appendChild(createNode('p', { text: feed.error }));
          }
          if (feed.state === 'failing' || feed.state === 'due') {
            const retryButton = createNode('button', {
              classNames: ['secondary-button'],
              text: feed.canRetry ? 'Retry now' : 'Retry scheduled',
              attributes: { type: 'button' },
            });
            retryButton.disabled = !feed.canRetry;
            retryButton.addEventListener('click', async () => {
              const ownsStatus = () => requestId === activeStatusRequestId &&
                requestBelongsToCurrentSession(requestGeneration, requestToken);
              if (retryButton.disabled || !ownsStatus()) return;
              retryButton.disabled = true;
              retryButton.textContent = 'Queuing…';
              try {
                const response = await authenticatedFetch('/app/status/retry', {
                  method: 'POST',
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify({ feed_key: feed.feedKey }),
                });
                if (!ownsStatus()) return;
                if (!response.ok) throw new Error('Retry request failed');
                statusLoaded = false;
                await loadStatus();
              } catch (_error) {
                if (!ownsStatus()) return;
                retryButton.textContent = 'Retry failed';
                retryButton.disabled = false;
              }
            });
            card.appendChild(retryButton);
          }
          syncHealth.appendChild(card);
        }
        settingsBody.appendChild(syncHealth);
      }

      settingsContent.replaceChildren(settingsBody);
    } catch (_error) {
      if (requestId === activeStatusRequestId && session.token === requestToken && session.status === 'authenticated') {
        settingsContent.textContent = 'Could not load status.';
      }
    }
  }

  function usesBrowserArticlesQuery(view) {
    // Read It Later exists only as the browser/articles saved stream.
    if (view?.kind === 'saved') return true;
    // Last 7 Days is the server's since/before query; only Today pages the reading list itself.
    if (view?.kind === 'last-7-days') return true;
    return Boolean(articleSearchQuery || articleReadFilter !== 'all' || articleKindFilter !== 'all' || getListSortOrder(view) !== 'newest');
  }

  function buildStreamParams(view, continuation) {
    const params = new URLSearchParams();
    params.set('s', view.streamId);
    params.set('n', String(client.INITIAL_ITEM_ID_LIMIT));
    if (view.kind === 'unread') {
      params.set('xt', 'user/-/state/com.google/read');
    }
    if (continuation) {
      params.set('c', continuation);
    }
    // Read It Later has its own section: leave the saved feed out of every other stream.
    params.set('xs', 'saved');
    return params;
  }

  function buildStreamIdsUrl(view, continuation) {
    if (usesBrowserArticlesQuery(view)) {
      return buildBrowserArticlesUrl(view, continuation);
    }
    return '/reader/api/0/stream/items/ids?' + buildStreamParams(view, continuation).toString();
  }

  // A first visit needs membership and bodies together; one stream/contents
  // page delivers both instead of ids followed by chunked body requests.
  function buildStreamContentsUrl(view) {
    return '/reader/api/0/stream/contents?' + buildStreamParams(view, '').toString();
  }

  async function loadStreamContentsPage(view, generation, token, stateVersion) {
    const payload = await authenticatedJson(buildStreamContentsUrl(view));
    if (!requestBelongsToCurrentSession(generation, token)) return { itemRefs: [] };
    if (!payload || !Array.isArray(payload.items)) throw new Error('Invalid stream contents response');
    if (offlineLibrary && !isOfflineReading()) void offlineLibrary.storeBodies(payload.items).catch(() => {});
    const itemRefs = [];
    for (const item of payload.items) {
      const itemId = mergeArticleIntoCache(item, generation, stateVersion);
      if (itemId) itemRefs.push({ id: itemId, contentVersion: item.contentVersion });
    }
    markContentLoaded(itemRefs.map((itemRef) => itemRef.id));
    const continuation = payload.continuation ? String(payload.continuation) : '';
    // The server ends a page early once its bodies reach its budget, and says so.
    const cutShort = Boolean(continuation) && payload.bodyBudgetReached === true;
    return { itemRefs, continuation, cutShort };
  }

  function buildBrowserArticlesUrl(view, continuation, options) {
    const query = options?.query || getArticleQuery(view.id);
    const params = new URLSearchParams({ stream: view.streamId, q: query.q, filter: query.filter,
      sort: query.sort, limit: String(options?.limit || (view.kind === 'saved' ? 100 : client.INITIAL_ITEM_ID_LIMIT)) });
    if (query.kind && query.kind !== 'all') params.set('kind', query.kind);
    if (view.kind === 'saved' && query.length && query.length !== 'any') params.set('length', query.length);
    if (client.isTimeWindowView(view)) {
      const bounds = options?.dayBounds || query.dayBounds || client.getViewDayBounds(view);
      params.set('since', new Date(bounds.startSeconds * 1000).toISOString());
      params.set('before', new Date(bounds.endSeconds * 1000).toISOString());
    }
    if (options?.before) params.set('before', options.before);
    if (continuation) params.set('continuation', continuation);
    return '/api/v1/browser/articles?' + params.toString();
  }

  function normalizeMembershipPayload(payload) {
    if (Array.isArray(payload?.itemIds)) {
      return { itemRefs: payload.itemIds.map((id) => ({ id: String(id) })), continuation: payload.continuation || '' };
    }
    return payload;
  }

  function getRetainedTailIds(viewId, payload) {
    const state = getViewState(viewId, false);
    const view = views.find((candidate) => candidate.id === viewId);
    if (!payload.continuation || !state?.hasMembership || state.query.q || state.query.filter !== 'all' ||
        ['unread', 'recent', 'starred'].includes(view?.kind)) {
      return [];
    }
    const returnedIds = new Set((payload.itemRefs || []).map((itemRef) => String(itemRef.id)));
    return state.itemIds.filter((itemId) => !returnedIds.has(itemId));
  }

  function applyMembershipPayload(viewId, payload, options) {
    if (!views.some((view) => view.id === viewId)) {
      return [];
    }
    const state = getViewState(viewId);
    if (!state) {
      return [];
    }

    const returnedIds = [...new Set((payload.itemRefs || []).map((itemRef) => String(itemRef.id)).filter(Boolean))];
    const continuation = payload.continuation ? String(payload.continuation) : '';
    const isContinuationPage = Boolean(options?.continuation);
    if (!isContinuationPage) {
      state.membershipEpoch += 1;
      state.appliedRootRequestId = options?.rootRequestId ?? state.rootRequestId;
      if (viewId === activeViewId) {
        activeItemIdsPageRequest = null;
        isLoadingItemIdsPage = false;
      }
    }
    if (isContinuationPage) {
      for (const itemId of returnedIds) state.confirmedItemIds.add(itemId);
      const knownIds = new Set(state.itemIds);
      state.itemIds.push(...returnedIds.filter((itemId) => !knownIds.has(itemId)));
      state.continuation = continuation && continuation !== options.continuation ? continuation : '';
    } else if (continuation) {
      state.confirmedItemIds = new Set(returnedIds);
      const retainedTail = getRetainedTailIds(viewId, payload);
      state.itemIds = [...returnedIds, ...retainedTail];
      state.continuation = continuation;
    } else {
      state.confirmedItemIds = new Set(returnedIds);
      state.itemIds = returnedIds;
      state.continuation = '';
    }
    if (isContinuationPage && !continuation) state.itemIds = [...state.confirmedItemIds];
    state.itemIds = withKeptItemIds(state, state.itemIds, state.continuation);
    state.hasMembership = true;
    const memberIds = new Set(state.itemIds);
    for (const id of state.publicationDates.keys()) {
      if (!memberIds.has(id)) state.publicationDates.delete(id);
    }
    state.refreshedAt = Date.now();
    if (!state.selectedItemId || !memberIds.has(state.selectedItemId)) {
      const view = views.find((candidate) => candidate.id === viewId);
      state.selectedItemId = client.isTimeWindowView(view) ? null : state.itemIds[0] || null;
    }

    if (viewId === activeViewId) {
      if (getActiveView()?.kind === 'recommended') renderFeeds();
      activeLoadedQueryKey = state.queryKey;
      const preservedScrollTop = getArticleScrollTop();
      itemIds = [...state.itemIds];
      nextItemIdsContinuation = state.continuation;
      selectedItemId = heldReaderArticle?.viewId === activeViewId ? heldReaderArticle.itemId : state.selectedItemId;
      syncLoadedItemsFromCache();
      renderArticles();
      renderReader();
      restoreArticleScrollTop(preservedScrollTop);
    }

    return returnedIds;
  }

  async function loadRecommendations(view, query, generation, token, stateVersion, rootRequestId) {
    const load = beginForYouPoolLoad(generation, token, stateVersion);
    try { return await loadRankedRecommendations(view, query, stateVersion, rootRequestId, load); }
    finally { endForYouPoolLoad(load); }
  }

  async function loadRankedRecommendations(view, query, stateVersion, rootRequestId, load) {
    const { generation, token } = load;
    if(isOfflineReading())throw new Error('For You requires an online connection.');
    // Without a text search or a length filter (both read bodies), ask for the
    // ranked pool without bodies: one request instead of a page per 50 stories,
    // and bodies load only for rows shown, reusing cached copies at the
    // server's version. A server without the mode answers with a body page.
    const asksForMetadata = !query.q && (query.length || 'any') === 'any';
    const entries = new Map(); const seen = new Set(); let continuation = ''; let bodiless = false;
    do {
      const params = new URLSearchParams({view:'for-you',limit:'100'});
      if (asksForMetadata && !continuation) params.set('content', 'none');
      if (continuation) params.set('continuation', continuation);
      const payload = await authenticatedJson('/api/v1/recommendations?' + params);
      if (!requestBelongsToCurrentSession(generation, token)) return { itemRefs: [] };
      if (!Array.isArray(payload?.items)) throw new Error('Invalid recommendation response');
      for (const entry of payload.items) {
        const id = client.normalizeBrowserItemId(String(entry.readerId || ''));
        if (!id) throw new Error('Recommendation is missing its reader identity');
        entries.set(id, {...entry,readerId:id});
      }
      if (activeViewId === view.id && (!rootRequestId || getViewState(view.id,false)?.rootRequestId===rootRequestId)) articlesStatus.textContent = 'Loading complete recommendations… ' + entries.size + ' found.';
      bodiless = payload.content === 'none';
      continuation = bodiless ? '' : payload.continuation || '';
      if (continuation && seen.has(continuation)) throw new Error('Repeated recommendation continuation');
      seen.add(continuation);
    } while (continuation);
    if (!requestBelongsToCurrentSession(generation, token) ||
        (rootRequestId && getViewState(view.id, false)?.rootRequestId !== rootRequestId)) return {itemRefs:[]};
    let selected = []; let rank = 0; const mergedIds = []; const poolReadStates = [];
    for (const [id, entry] of entries) {
      if(recommendationExclusions.has(id))continue;
      const subscription = subscriptions.find(feed=>{try {return decodeURIComponent(new URL(feed.url,config.baseUrl).pathname.split('/feed/')[1]||'')===entry.feedKey;}catch(_){return false;}});
      const categories = ['user/-/state/com.google/reading-list',...(subscription?.categories||[]).map(category=>category.id)];
      if (forYouReadState(id, entry.isRead === true, load.version)) categories.push('user/-/state/com.google/read');
      if (entry.isStarred) categories.push('user/-/state/com.google/starred');
      const fields = {id, nativeId:entry.id, title:entry.title, author:entry.author,
        published: Math.floor(Date.parse(entry.receivedAt)/1000), categories,
        origin:{title:entry.source,streamId:subscription?.id},
        alternate:entry.originalURL ? [{href:entry.originalURL}] : [],
        wordCount: entry.wordCount, mediaKind: entry.mediaKind, durationSeconds: entry.durationSeconds,
        // Sent with bodies always, and without them once the server has stored it.
        ...(typeof entry.isPaywalled === 'boolean' ? {isPaywalled: entry.isPaywalled} : {})};
      let mergedId;
      if (!bodiless) {
        mergedId = mergeArticleIntoCache({...fields, summary:{content:entry.text || entry.html || ''},content:{content:entry.html || ''}}, generation, stateVersion);
        if (mergedId) mergedIds.push(mergedId);
      } else {
        const cached = articleCache.get(id);
        if (cached && cached.contentVersion != null && String(cached.contentVersion) === String(entry.contentVersion)) {
          // The body we hold is current: keep it, refresh the list fields.
          mergedId = mergeArticleIntoCache({...cached, ...fields}, generation, stateVersion);
          if (mergedId) mergedIds.push(mergedId);
        } else {
          // Missing or older body: it loads below or when the row is shown.
          if (generation === accountGeneration) articleCache.delete(id);
          mergedId = mergeArticleMetadataIntoCache({...fields, contentVersion: entry.contentVersion}, generation, stateVersion);
        }
      }
      if (!mergedId) continue;
      const item = articleCache.get(mergedId) || articleMetadataCache.get(mergedId);
      poolReadStates.push([id, getArticleState(item, 'read')]);
      recommendationDetails.set(id,{feedKey:entry.feedKey,streamId:subscription?.id,discovery:entry.discovery,score:entry.score,explanation:entry.explanation,matchedTopics:entry.matchedTopics,published:item.published,rank:rank++});
      if ((query.filter === 'unread' && getArticleState(item,'read')) ||
          (query.filter === 'read' && !getArticleState(item,'read'))) continue;
      if (!client.matchesArticleTimeBox(item, query.kind || 'all', query.length || 'any')) continue;
      const text = [entry.title,entry.author,entry.source,entry.text,client.sanitizeArticleHtml(entry.html || '').replace(/<[^>]*>/g,' ')].join(' ').toLocaleLowerCase();
      if (query.q && !text.includes(query.q.toLocaleLowerCase())) continue;
      selected.push({id,published:item.published,score:Number(entry.score)||0,contentVersion:bodiless ? entry.contentVersion : undefined});
    }
    if (query.sort === 'score') selected.sort((a,b)=>b.score-a.score || b.published-a.published || Number(b.id)-Number(a.id));
    else if (['newest','oldest'].includes(query.sort)) selected.sort((a,b)=>(query.sort==='oldest'?-1:1)*(b.published-a.published || Number(b.id)-Number(a.id)));
    markContentLoaded(mergedIds); trimArticleCache(); trimArticleMetadataCache();
    storeForYouPool(poolReadStates, load);
    if (bodiless) {
      // Rows open with their previews and pictures, as when every page carried
      // bodies. The list waits only for the first chunk (the top of the list);
      // the rest of the first window (at most 200, not the whole pool) loads
      // behind it, and each chunk fills its rows in as it arrives. Later
      // windows load as they are shown.
      const missingIds = selected.slice(0, ARTICLE_WINDOW_SIZE).map((item) => item.id).filter((id) => !articleCache.has(id));
      if (missingIds.length > 0) await ensureArticleContent(missingIds.slice(0, client.CONTENT_CHUNK_SIZE), { generation, token });
      if (!requestBelongsToCurrentSession(generation, token)) return { itemRefs: [] };
      const laterIds = missingIds.slice(client.CONTENT_CHUNK_SIZE);
      // A failed chunk is not lost: its rows stay unloaded, and the row loader
      // asks for them again when they are shown.
      if (laterIds.length > 0) void ensureArticleContent(laterIds, { generation, token }).catch(() => {});
    }
    return {itemRefs:selected.map(item=>item.contentVersion === undefined ? {id:item.id} : {id:item.id,contentVersion:item.contentVersion}),continuation:''};
  }

  function getPersonalizationService() {
    if (!personalizationService && window.__PIGEON_PERSONALIZATION__) {
      personalizationService = window.__PIGEON_PERSONALIZATION__.create({authenticatedJson,authenticatedFetch,
        getSessionIdentity:()=>accountGeneration + ':' + session.token,
        onResetStateChanged:()=>renderArticleActions()});
    }
    return personalizationService;
  }

  function mountPersonalization() {
    const service = getPersonalizationService();
    if (service && !personalizationPanel) personalizationPanel = service.mount({container:personalizationContent,
      onChanged:async()=>{
        recommendationEpoch++;
        recommendationExclusions.clear();
        // The ranking changed: stories hidden before count again until the pool reloads.
        markForYouPoolStale();
        renderForYouCount();
        for(const key of inFlightMembershipRequests.keys()) if(key.includes('for-you'))inFlightMembershipRequests.delete(key);
        for (const [key,state] of viewStates) if (state.viewId === 'for-you') viewStates.delete(key);
        if (activeViewId === 'for-you') await loadActiveView();
      }});
  }

  async function sendArticleFeedback(type) {
    if (pendingFeedback || !selectedItemId || !articleCache.has(selectedItemId)) return;
    const service = getPersonalizationService(); if (!service || service.isResetting()) return;
    const request = {generation:accountGeneration,token:session.token,itemId:selectedItemId,selectionId:readerActionSelectionId,reset:service.getResetGeneration()};
    pendingFeedback = request; renderArticleActions();
    const current = ()=>pendingFeedback===request && requestBelongsToCurrentSession(request.generation,request.token) && service.getResetGeneration()===request.reset;
    try {
      await service.feedback(request.itemId,type);
      if (!current()) return;
      if (['not_interested', 'hide_story', 'already_known', 'mute_source'].includes(type)) {
        const excluded = new Set([request.itemId]);
        const currentItem = articleCache.get(request.itemId);
        const source = recommendationDetails.get(request.itemId)?.feedKey;
        if (type === 'mute_source') for (const [id, detail] of recommendationDetails) {
          if ((source && source === detail.feedKey) || (currentItem?.origin?.streamId && currentItem.origin.streamId === detail.streamId)) excluded.add(id);
        }
        for (const id of excluded) { recommendationExclusions.add(id); keptItemIds.ids.delete(id); }
        // Outside For You the source's other pool stories are not known here: ask again.
        if (type === 'mute_source') markForYouPoolStale();
        renderForYouCount();
        for (const state of viewStates.values()) if (state.viewId==='for-you') {
          state.itemIds=state.itemIds.filter(id=>!excluded.has(id));
          for (const id of excluded) state.confirmedItemIds.delete(id);
          state.hasMembership=true; state.continuation=''; state.membershipEpoch++; state.rootRequestId=++membershipRootRequestId;
        }
        if (activeViewId==='for-you') {
          if (excluded.has(selectedItemId)) heldReaderArticle={itemId:selectedItemId,viewId:activeViewId,queryKey:getViewQueryKey(activeViewId)};
          itemIds=itemIds.filter(id=>!excluded.has(id));
          renderArticles();
        }
      }
      if (request.selectionId===readerActionSelectionId) readerActionMessage={
        more_like_this:'Preference saved: more like this.', not_interested:'Preference saved: not interested.',
        mute_source:'Source muted in For You.', less_like_this:'You’ll see less about this topic.',
        more_analysis:'You’ll see more long-form analysis.', hide_story:'Hidden from For You.', already_known:'Marked as already known.'
      }[type];
    } catch (error) {
      if (current() && error?.code!=='personalization_superseded' && request.selectionId===readerActionSelectionId) readerActionMessage='Could not save preference. Try again.';
    } finally { if (pendingFeedback===request) {pendingFeedback=null; renderArticleActions();} }
  }
  for (const button of preferenceButtons) button.addEventListener('click', () => {
    document.getElementById('article-actions-menu').open = false;
    void sendArticleFeedback(button.dataset.preference);
  });
  moreLikeButton.addEventListener('click',()=>{void sendArticleFeedback('more_like_this');});
  notInterestedButton.addEventListener('click',()=>{void sendArticleFeedback('not_interested');});

  function requestMembershipPage(view, continuation, options) {
    const generation = accountGeneration;
    const token = session.token;
    const pageKey = continuation || 'root';
    const queryKey = getViewQueryKey(view.id);
    const requestKey = generation + ':' + queryKey + ':' + pageKey;
    const existingRequest = inFlightMembershipRequests.get(requestKey);
    if (existingRequest) {
      return existingRequest;
    }

    const state = getViewState(view.id);
    const rootRequestId = continuation ? state.rootRequestId : ++membershipRootRequestId;
    if (!continuation) state.rootRequestId = rootRequestId;
    const stateVersion = articleStateMutationId;
    const querySnapshot = { ...getArticleQuery(view.id) };
    const loadsBodies = Boolean(options?.initial) && !continuation && view.kind !== 'recommended' && !usesBrowserArticlesQuery(view);
    const requestPromise = (view.kind === 'recommended' ? loadRecommendations(view, querySnapshot, generation, token, stateVersion, rootRequestId)
      : loadsBodies ? loadStreamContentsPage(view, generation, token, stateVersion)
      : authenticatedJson(buildStreamIdsUrl(view, continuation)))
      .then((rawPayload) => {
        const payload = normalizeMembershipPayload(rawPayload);
        if (!requestBelongsToCurrentSession(generation, token)) {
          return null;
        }
        if (!payload || !Array.isArray(payload.itemRefs)) {
          throw new Error('Invalid stream membership response');
        }
        const returnedIds = [
          ...new Set(payload.itemRefs.map((itemRef) => String(itemRef.id)).filter(Boolean)),
        ];
        return { payload, returnedIds, generation, token, viewId: view.id, rootRequestId, queryKey, stateVersion };
      })
      .finally(() => {
        if (inFlightMembershipRequests.get(requestKey) === requestPromise) {
          inFlightMembershipRequests.delete(requestKey);
        }
      });

    inFlightMembershipRequests.set(requestKey, requestPromise);
    return requestPromise;
  }

  async function revalidateActiveView(options) {
    if (!session.token || session.status !== 'authenticated') return;
    const activeView = getActiveView();
    if (!activeView) {
      if (!window.navigator || window.navigator.onLine !== false) {
        await loadSubscriptionsAndUnreadCounts(options);
      }
      return;
    }

    // Do not replace an open form or timeline on tab visibility changes.
    if (editorial.isView(activeView.id)) {
      if (options?.refreshUnread !== false) void refreshUnreadCounts();
      if (options?.explicit || options?.reconnected) await editorial.reload();
      return;
    }
    const generation = accountGeneration;
    const token = session.token;
    const requestId = activeViewRequestId;
    if (window.navigator && window.navigator.onLine === false && !offlineLibrary) {
      if (getViewState(activeView.id, false)?.hasMembership) {
        renderArticles();
        renderReader();
        articlesStatus.textContent = 'Offline · showing cached articles.';
      }
      return;
    }

    if (options?.refreshUnread !== false) void refreshUnreadCounts();
    // A new local day: reload the view for its new window (loadActiveView fixes it).
    const fixedBounds = viewDayBounds.get(activeView.id);
    if (fixedBounds && activeView.kind === 'last-7-days' &&
        fixedBounds.startSeconds !== client.getViewDayBounds(activeView).startSeconds) {
      await loadActiveView({ ...options, refreshUnread: false });
      return;
    }
    let expectedRootRequestId = null;
    try {
      const activeState = getViewState(activeView.id, false);
      const selectedTailId = activeState?.selectedItemId && activeState.itemIds.includes(activeState.selectedItemId)
        ? activeState.selectedItemId
        : null;
      const membershipRequest = requestMembershipPage(activeView, '', { refresh: true });
      expectedRootRequestId = getViewState(activeView.id, false)?.rootRequestId;
      const result = await membershipRequest;
      if (!result || result.queryKey !== getViewQueryKey(activeView.id) || !requestBelongsToCurrentSession(generation, token)) {
        return;
      }
      applyItemRefStates(result.payload.itemRefs, result.stateVersion);
      const windowRefs = new Map();
      for (const itemRef of result.payload.itemRefs) {
        if (windowRefs.size >= ARTICLE_WINDOW_SIZE) break;
        if (!windowRefs.has(String(itemRef.id))) windowRefs.set(String(itemRef.id), itemRef);
      }
      // Offline membership and bodies both come from the saved library, whose
      // refs carry no versions; re-reading every saved body would only repeat work.
      const staleIds = isOfflineReading()
        ? [...windowRefs.keys()].filter((itemId) => !articleCache.has(itemId))
        : [...windowRefs.values()].filter(needsBodyRefresh).map((itemRef) => String(itemRef.id));
      if (staleIds.length > 0) {
        await ensureArticleContent(staleIds, { generation, token, refresh: true });
      }
      const retainedTailIds = getRetainedTailIds(activeView.id, result.payload);
      if (selectedTailId && retainedTailIds.includes(selectedTailId) && !articleCache.has(selectedTailId)) {
        // A cached tail is outside the authoritative root. Its missing body must
        // not prevent current articles from replacing stale membership.
        try {
          await ensureArticleContent([selectedTailId], { generation, token });
        } catch (error) {
          if (error?.message === 'Incomplete article content response' &&
              requestBelongsToCurrentSession(generation, token) &&
              getViewState(activeView.id, false)?.rootRequestId === result.rootRequestId) {
            const state = getViewState(activeView.id, false);
            state.itemIds = state.itemIds.filter((itemId) => itemId !== selectedTailId);
          }
        }
      }
      const currentState = getViewState(activeView.id, false);
      if (requestBelongsToCurrentSession(generation, token) &&
          currentState?.rootRequestId === result.rootRequestId &&
          currentState.appliedRootRequestId !== result.rootRequestId) {
        applyMembershipPayload(activeView.id, result.payload, { continuation: '', rootRequestId: result.rootRequestId });
        if (activeView.id === activeViewId) {
          const visibleItemIds = getVisibleItemIds();
          if (!hasHeldReaderSelection() && (!selectedItemId || !visibleItemIds.includes(selectedItemId))) {
            selectedItemId = visibleItemIds[0] || null;
          }
          saveActiveViewState();
          renderArticles();
          renderReader();
          if (shouldAutoLoadWindow() && requestId === activeViewRequestId) {
            await continueLoadingWindow(requestId);
          }
        }
      }
    } catch (_error) {
      if (requestBelongsToCurrentSession(generation, token) && activeView.id === activeViewId &&
          getViewState(activeView.id, false)?.rootRequestId === expectedRootRequestId) {
        renderArticles();
        renderReader();
        articlesStatus.textContent = getViewState(activeView.id, false)?.hasMembership
          ? 'Refresh failed · showing cached articles.'
          : 'Could not load this view.';
      }
    }
  }

  function shouldContinueLoadingWindow() {
    if (!getActiveView()) {
      return false;
    }

    const visible = getVisibleItemIds();
    const state = getViewState(activeViewId);
    const kept = getKeptItemIds(state);
    return createPendingContentPlan(null).length > 0 ||
      ((visible.length < ARTICLE_WINDOW_SIZE || visible.some((id) => !state.confirmedItemIds.has(id) && !kept?.has(id))) &&
        !hasReachedWindowBoundary() && Boolean(nextItemIdsContinuation));
  }

  function shouldAutoLoadWindow() {
    if (isTodayView()) {
      return true;
    }
    const state = getViewState(activeViewId, false);
    if (isClientLengthFilterActive()) {
      if (createPendingContentPlan(null).length > 0) {
        return true;
      }
      const visible = getVisibleItemIds();
      return visible.length < ARTICLE_WINDOW_SIZE && (state?.lengthAutoPages || 0) < MAX_LENGTH_FILTER_AUTO_PAGES;
    }
    return Boolean(state?.windowNavigation);
  }

  async function continueLoadingWindow(requestId) {
    if (requestId !== activeViewRequestId || !shouldContinueLoadingWindow()) {
      return;
    }

    const pendingPlan = createPendingContentPlan(null);
    if (pendingPlan.length > 0) {
      await loadContentChunk(pendingPlan[0], requestId);
      return;
    }

    await loadNextItemIdsPage(requestId);
  }

  async function loadContentChunk(preferredItemId, requestId, options) {
    const plan = options?.forceItemIds?.length
      ? [...new Set(options.forceItemIds)].filter((itemId) => itemIds.includes(itemId))
      : createPendingContentPlan(preferredItemId);

    if (plan.length === 0) {
      renderArticles();
      renderReader();
      if (shouldAutoLoadWindow() && shouldContinueLoadingWindow()) {
        await continueLoadingWindow(requestId);
      }
      return;
    }

    const generation = accountGeneration;
    const token = session.token;
    inFlightContentIds = [...new Set([...inFlightContentIds, ...plan])];
    renderArticles();

    const stateBefore = getViewState(activeViewId, false);
    const membershipEpoch = stateBefore?.membershipEpoch;
    const loadedContentCountBefore = stateBefore?.contentLoadedIds.size ?? 0;
    const itemCountBefore = itemIds.length;
    const continuationBefore = nextItemIdsContinuation;
    try {
      const returnedItemCount = await ensureArticleContent(plan, { generation, token });
      if (
        requestId !== activeViewRequestId ||
        stateBefore?.membershipEpoch !== membershipEpoch ||
        !requestBelongsToCurrentSession(generation, token)
      ) {
        return;
      }

      const visibleItemIds = getVisibleItemIds();
      if (!hasHeldReaderSelection() && (!selectedItemId || !visibleItemIds.includes(selectedItemId))) {
        selectedItemId = visibleItemIds[0] || null;
      }
      saveActiveViewState();
      renderArticles();
      renderReader();
      const stateAfter = getViewState(activeViewId, false);
      const madeProgress =
        returnedItemCount > 0 ||
        (stateAfter?.contentLoadedIds.size ?? 0) > loadedContentCountBefore ||
        itemIds.length > itemCountBefore ||
        nextItemIdsContinuation !== continuationBefore;
      if (
        shouldAutoLoadWindow() && madeProgress &&
        shouldContinueLoadingWindow()
      ) {
        await continueLoadingWindow(requestId);
      }
    } catch (_error) {
      if (requestId === activeViewRequestId && stateBefore?.membershipEpoch === membershipEpoch &&
          requestBelongsToCurrentSession(generation, token)) {
        renderArticles();
        renderReader();
        articlesStatus.textContent = 'Could not load article bodies.';
      }
    } finally {
      refreshInFlightContentIds();
    }
  }

  async function loadNextItemIdsPage(requestId) {
    const activeView = getActiveView();
    const activeState = activeView ? getViewState(activeView.id) : null;
    const continuation = activeState?.continuation || nextItemIdsContinuation;
    if (!activeView || !continuation || isLoadingItemIdsPage || hasReachedWindowBoundary()) {
      return;
    }

    const pageRequest = { viewId: activeView.id, epoch: activeState.membershipEpoch };
    const stateVersion = articleStateMutationId;
    if (isClientLengthFilterActive(activeView)) {
      activeState.lengthAutoPages = (activeState.lengthAutoPages || 0) + 1;
    }
    activeItemIdsPageRequest = pageRequest;
    isLoadingItemIdsPage = true;
    renderArticles();

    try {
      const payload = normalizeMembershipPayload(await authenticatedJson(buildStreamIdsUrl(activeView, continuation)));
      if (requestId !== activeViewRequestId || activeItemIdsPageRequest !== pageRequest ||
          activeState.membershipEpoch !== pageRequest.epoch) {
        return;
      }
      applyItemRefStates(payload.itemRefs, stateVersion);

      const knownIds = new Set(itemIds);
      const appendedIds = [];
      for (const itemRef of payload.itemRefs || []) {
        const itemId = String(itemRef.id);
        activeState.confirmedItemIds.add(itemId);
        if (!knownIds.has(itemId)) {
          knownIds.add(itemId);
          appendedIds.push(itemId);
        }
      }

      itemIds.push(...appendedIds);
      const returnedContinuation = payload.continuation ? String(payload.continuation) : '';
      nextItemIdsContinuation =
        returnedContinuation && (appendedIds.length > 0 || returnedContinuation !== continuation)
          ? returnedContinuation
          : '';
      // Retained cached rows are provisional until this root's complete
      // pagination confirms membership. A repeated cursor is not completion.
      if (!returnedContinuation) itemIds = [...activeState.confirmedItemIds];
      itemIds = withKeptItemIds(activeState, itemIds, nextItemIdsContinuation);
      const previousSelection = selectedItemId;
      if (!hasHeldReaderSelection() && selectedItemId && !itemIds.includes(selectedItemId)) {
        selectedItemId = getVisibleItemIds()[0] || null;
      }
      if (activeState) {
        activeState.itemIds = [...itemIds];
        const memberIds = new Set(itemIds);
        for (const id of activeState.publicationDates.keys()) {
          if (!memberIds.has(id)) activeState.publicationDates.delete(id);
        }
        activeState.selectedItemId = selectedItemId;
        activeState.continuation = nextItemIdsContinuation;
        activeState.hasMembership = true;
      }
      activeItemIdsPageRequest = null;
      isLoadingItemIdsPage = false;
      renderArticles();
      renderReader();
      const selectionChanged = previousSelection !== selectedItemId;

      if (appendedIds.length > 0 || (selectionChanged && selectedItemId && !articleCache.has(selectedItemId))) {
        await loadContentChunk(selectionChanged && selectedItemId ? selectedItemId : appendedIds[0], requestId);
      } else if (shouldAutoLoadWindow()) {
        await continueLoadingWindow(requestId);
      }
    } catch (_error) {
      if (requestId !== activeViewRequestId || activeItemIdsPageRequest !== pageRequest ||
          activeState.membershipEpoch !== pageRequest.epoch) {
        return;
      }
      activeItemIdsPageRequest = null;
      isLoadingItemIdsPage = false;
      renderArticles();
      renderReader();
      if (session.token) {
        articlesStatus.textContent = 'Could not load more articles.';
      }
    }
  }

  async function loadActiveView(options) {
    const activeView = getActiveView();
    if (!activeView) {
      resetReaderState();
      return;
    }

    const requestId = activeViewRequestId + 1;
    activeViewRequestId = requestId;
    cancelContentLoads();
    if (editorial.isView(activeView.id)) {
      itemIds = [];
      nextItemIdsContinuation = '';
      activeItemIdsPageRequest = null;
      isLoadingItemIdsPage = false;
      selectedItemId = null;
      heldReaderArticle = null;
      activeLoadedQueryKey = getViewQueryKey(activeView.id);
      renderedArticleListIdentity = activeLoadedQueryKey;
      loadMoreButton.classList.add('hidden');
      renderFeeds();
      renderArticles();
      renderReader();
      return editorial.enter(activeView.id);
    }
    void editorial.enter('');
    if (activeView.kind === 'last-7-days') viewDayBounds.set(activeView.id, client.getViewDayBounds(activeView));
    const state = getViewState(activeView.id);
    activeLoadedQueryKey = state.queryKey;
    itemIds = [...state.itemIds];
    nextItemIdsContinuation = state.continuation;
    activeItemIdsPageRequest = null;
    isLoadingItemIdsPage = false;
    syncLoadedItemsFromCache();
    selectedItemId = state.selectedItemId && itemIds.includes(state.selectedItemId)
      ? state.selectedItemId
      : isTimeWindowView()
        ? null
        : itemIds[0] || null;
    state.selectedItemId = selectedItemId;
    articlesStatus.textContent = state.hasMembership ? 'Refreshing…' : 'Loading articles…';
    clearElement(articlesList);
    loadMoreButton.classList.add('hidden');
    renderFeeds();
    renderArticles();
    renderReader();
    restoreArticleScrollTop(state.scrollTop);

    if (!state.hasMembership) {
      let expectedRootRequestId = null;
      try {
        const membershipRequest = requestMembershipPage(activeView, '', { initial: true });
        expectedRootRequestId = state.rootRequestId;
        const result = await membershipRequest;
        if (!result || requestId !== activeViewRequestId || !requestBelongsToCurrentSession(result.generation, result.token) ||
            result.queryKey !== getViewQueryKey(activeView.id) ||
            getViewState(activeView.id, false)?.rootRequestId !== result.rootRequestId) {
          return;
        }
        applyMembershipPayload(activeView.id, result.payload, { continuation: '', rootRequestId: result.rootRequestId });
        markContentLoaded(result.returnedIds.filter((itemId) => articleCache.has(itemId)));
        const currentState = getViewState(activeView.id);
        itemIds = [...currentState.itemIds];
        nextItemIdsContinuation = currentState.continuation;
        selectedItemId = currentState.selectedItemId;
        // applyMembershipPayload already rendered this view; only start body
        // loading when something is still missing or the window auto-extends.
        const preferredItemId = isTimeWindowView() ? null : selectedItemId;
        if (itemIds.length > 0 && (shouldAutoLoadWindow() || createPendingContentPlan(preferredItemId).length > 0)) {
          await loadContentChunk(preferredItemId, requestId);
        } else if (result.payload.cutShort && nextItemIdsContinuation) {
          // A page of long stories holds only a few; fetch the rest of a first
          // page's ids now rather than leaving them behind "Load more".
          saveActiveViewState();
          await loadNextItemIdsPage(requestId);
        } else {
          saveActiveViewState();
        }
      } catch (_error) {
        if (requestId === activeViewRequestId && session.token && state.rootRequestId === expectedRootRequestId) {
          renderArticles();
          renderReader();
          articlesStatus.textContent = 'Could not load this view.';
        }
      }
      return;
    }

    void revalidateActiveView(options);
  }

  async function markAllAsRead() {
    if (markAllAsReadButton.disabled) return;
    return markArticleRangeRead('all');
  }

  function getArticleState(item, field) {
    return Array.isArray(item?.categories) && item.categories.includes('user/-/state/com.google/' + field);
  }

  function withArticleState(item, field, target) {
    const tag = 'user/-/state/com.google/' + field;
    const categories = (item.categories || []).filter((category) => category !== tag);
    if (target) categories.push(tag);
    return { ...item, categories };
  }

  function hasHeldReaderSelection() {
    return heldReaderArticle?.viewId === activeViewId && heldReaderArticle.itemId === selectedItemId &&
      heldReaderArticle.queryKey === getViewQueryKey(activeViewId) &&
      articleCache.has(selectedItemId);
  }

  function renderArticleActions() {
    refreshArticleContextMenu();
    renderArticleQueryControls();
    const target = JSON.stringify([activeViewId, selectedItemId, getViewQueryKey(activeViewId)]);
    if (readerActionTarget !== target) {
      readerActionTarget = target;
      readerActionSelectionId += 1;
      readerActionMessage = '';
    }
    const isPending = Boolean(pendingArticleMutation && pendingArticleMutation.selectionId === readerActionSelectionId);
    const article = loadedItemsById[selectedItemId];
    const isRead = getArticleState(article, 'read');
    const isStarred = getArticleState(article, 'starred');
    const disabled = session.status !== 'authenticated' || !selectedItemId ||
      !articleCache.has(selectedItemId) || Boolean(pendingArticleMutation);
    moreLikeButton.disabled = disabled || isOfflineReading() || Boolean(pendingFeedback) || Boolean(personalizationService?.isResetting());
    notInterestedButton.disabled = moreLikeButton.disabled;
    for (const button of preferenceButtons) button.disabled = moreLikeButton.disabled;
    markUnreadButton.disabled = disabled;
    markUnreadButton.setAttribute('aria-disabled', disabled ? 'true' : 'false');
    markUnreadButton.setAttribute('aria-busy', isPending && pendingArticleMutation.field === 'read' ? 'true' : 'false');
    markUnreadButton.setAttribute('aria-label', 'Mark selected article as ' + (isRead ? 'unread' : 'read'));
    markUnreadButton.setAttribute('data-read', isRead ? 'true' : 'false');
    markUnreadButton.setAttribute('title', (isRead ? 'Mark unread' : 'Mark read') + ' (' + String(markUnreadButton.getAttribute('aria-keyshortcuts') || 'M').toUpperCase() + ')');
    markUnreadButton.textContent = isPending && pendingArticleMutation.field === 'read'
      ? 'Saving…' : isRead ? 'Mark unread' : 'Mark read';
    starArticleButton.disabled = disabled;
    starArticleButton.setAttribute('aria-pressed', isStarred ? 'true' : 'false');
    starArticleButton.setAttribute('aria-label', (isStarred ? 'Unstar' : 'Star') + ' selected article');
    starArticleButton.textContent = isPending && pendingArticleMutation.field === 'starred'
      ? 'Saving…' : isStarred ? '★ Starred' : '☆ Star';
    undoArticleButton.classList.toggle('hidden', !undoArticleMutation);
    undoArticleButton.disabled = !undoArticleMutation || Boolean(pendingArticleMutation);
    undoArticleButton.setAttribute('aria-label', undoArticleMutation
      ? 'Undo ' + undoArticleMutation.action + ' for ' + undoArticleMutation.title : 'Undo article action');
    const savedArticle = isSavedItem(article);
    if (savedArticle) {
      markUnreadButton.setAttribute('data-icon', 'archive');
      markUnreadButton.setAttribute('aria-label', isRead ? 'Move back to Unread' : 'Archive');
      markUnreadButton.setAttribute('title', (isRead ? 'Unarchive' : 'Archive') + ' (' + String(markUnreadButton.getAttribute('aria-keyshortcuts') || 'M').toUpperCase() + ')');
      if (!(isPending && pendingArticleMutation.field === 'read')) markUnreadButton.textContent = isRead ? 'Unarchive' : 'Archive';
    } else {
      markUnreadButton.setAttribute('data-icon', 'check');
    }
    // Saved items never show in Starred, so a star there would do nothing visible.
    starArticleButton.classList.toggle('hidden', savedArticle);
    copyLinkButton.classList.toggle('hidden', !savedArticle);
    copyLinkButton.disabled = !article?.alternate?.[0]?.href;
    removeSavedButton.classList.toggle('hidden', !savedArticle);
    removeSavedButton.disabled = disabled || Boolean(pendingSavedRemoval) || isOfflineReading();
    removeSavedButton.setAttribute('aria-busy', pendingSavedRemoval?.itemId === selectedItemId ? 'true' : 'false');
    readerActionStatus.textContent = readerActionMessage;
  }

  // field 'removed': the item no longer exists, so it leaves every collection.
  function reconcileArticleCollections(itemId, field, target) {
    let activeAffected = false;
    const article = loadedItemsById[itemId];
    const removed = field === 'removed';
    for (const state of viewStates.values()) {
      const viewId = state.viewId;
      const view = views.find((candidate) => candidate.id === viewId);
      if (removed && !state.itemIds.includes(itemId) && !state.confirmedItemIds.has(itemId)) continue;
      if (!view || (!removed && (field === 'starred' ? view.kind !== 'starred' :
          !['unread', 'recent'].includes(view.kind) && state.query.filter === 'all'))) continue;
      const read = field === 'read' ? target : getArticleState(article, 'read');
      const starred = field === 'starred' ? target : getArticleState(article, 'starred');
      const inScope = !(view.kind==='recommended'&&recommendationExclusions.has(itemId)) && (view.kind !== 'starred' || starred);
      const readMatches = (state.query.filter !== 'unread' || !read) && (state.query.filter !== 'read' || read);
      const queryKind = state.query?.kind || 'all';
      const queryLength = state.query?.length || 'any';
      const timeBoxMatches = (queryKind === 'all' && queryLength === 'any') ||
        (article
          ? client.matchesArticleTimeBox(
              view.kind === 'saved'
                ? {
                    mediaKind: article.mediaKind === 'video' || Boolean(client.extractYouTubeVideoId(article.alternate?.[0]?.href)) ? 'video' : 'text',
                    wordCount: article.wordCount,
                    durationSeconds: article.durationSeconds,
                  }
                : article,
              queryKind,
              queryLength,
            )
          : state.itemIds.includes(itemId));
      const belongs = !removed && inScope && readMatches && timeBoxMatches;
      // A row of the open list that only left its read filter stays in place;
      // bulk marks, Starred membership and For You exclusions still remove it.
      const keepsRow = !removed && inScope && timeBoxMatches && !readMatches && field === 'read' && pendingArticleMutation?.kind !== 'bulk' &&
        state.queryKey === getViewQueryKey(activeViewId) && state.itemIds.includes(itemId);
      // Saved items belong to Read It Later only, never to All, Unread, Read or Starred.
      const scopeMatches = (['all', 'unread', 'recent', 'starred'].includes(view.kind) && !isSavedItem(article)) ||
        (view.kind === 'saved' && isSavedItem(article)) ||
        (view.kind === 'feed' && article?.origin?.streamId === view.streamId) ||
        (view.kind === 'folder' && article?.categories?.includes(view.streamId));
      if (belongs && state.hasMembership && !state.itemIds.includes(itemId) &&
          (state.locallyRemovedIds.has(itemId) || (!state.query.q && scopeMatches))) {
        state.itemIds.push(itemId);
        state.itemIds.sort(getViewItemComparator(state));
        state.confirmedItemIds.add(itemId);
        state.locallyRemovedIds.delete(itemId);
      } else if (belongs) {
        getKeptItemIds(state)?.delete(itemId);
      } else if (keepsRow) {
        if (keptItemIds.queryKey !== state.queryKey) keptItemIds = { queryKey: state.queryKey, ids: new Set() };
        keptItemIds.ids.add(itemId);
      } else {
        if (state.itemIds.includes(itemId)) state.locallyRemovedIds.add(itemId);
        state.itemIds = state.itemIds.filter((id) => id !== itemId);
        state.confirmedItemIds.delete(itemId);
        getKeptItemIds(state)?.delete(itemId);
      }
      state.membershipEpoch += 1;
      state.rootRequestId = ++membershipRootRequestId;
      state.appliedRootRequestId = 0;
      if (state.queryKey === getViewQueryKey(activeViewId)) {
        activeAffected = true;
        if (!belongs && !keepsRow && selectedItemId === itemId) heldReaderArticle = { itemId, viewId, queryKey: state.queryKey };
        if (belongs && heldReaderArticle?.itemId === itemId) heldReaderArticle = null;
        itemIds = [...state.itemIds];
        activeItemIdsPageRequest = null;
        isLoadingItemIdsPage = false;
      }
    }
    // Detach older root requests so the next visit starts an authoritative query.
    inFlightMembershipRequests.clear();
    return activeAffected;
  }

  function applyArticleState(itemId, field, target, manual) {
    const version = ++articleStateMutationId;
    if (articleCache.has(itemId) || articleMetadataCache.has(itemId) || inFlightContentRequests.has(itemId)) {
      const versions = articleStateMutations.get(itemId) || {};
      versions[field] = { version, target };
      articleStateMutations.set(itemId, versions);
    }
    for (const cache of [articleCache, articleMetadataCache]) {
      const item = cache.get(itemId);
      if (item) cache.set(itemId, withArticleState(item, field, target));
    }
    if (field === 'read' && manual) {
      if (target) manuallyUnreadItemIds.delete(itemId);
      else manuallyUnreadItemIds.add(itemId);
    }
    if (field === 'read') {
      editorial.readChanged(itemId, target);
      if (forYouPoolLoads.size || forYouPool?.read.has(itemId)) forYouReadVersions.set(itemId, { version, read: target });
      recordForYouReadState(itemId, target);
    }
    const current = articleCache.get(itemId) || articleMetadataCache.get(itemId);
    if (current) loadedItemsById[itemId] = current;
    return reconcileArticleCollections(itemId, field, target);
  }

  async function toggleSelectedArticleState(field) {
    if (!articleCache.has(selectedItemId)) return;
    // Saved items never appear in Starred, so S does nothing for them.
    if (field === 'starred' && isSavedItem(loadedItemsById[selectedItemId])) return;
    return mutateArticleState(selectedItemId, field, !getArticleState(loadedItemsById[selectedItemId], field));
  }

  async function undoLastArticleMutation() {
    const undo = undoArticleMutation;
    if (!undo || !requestBelongsToCurrentSession(undo.generation, undo.token)) return;
    if (undo.kind === 'bulk') return undoBulkArticleMutation(undo);
    return mutateArticleState(undo.itemId, undo.field, undo.previous, { undo });
  }

  async function mutateArticleState(itemId, field, target, options) {
    const item = loadedItemsById[itemId] || options?.undo?.itemSnapshot;
    if (session.status !== 'authenticated' || !item || pendingArticleMutation) return;
    const request = {
      itemId, field, target, generation: accountGeneration, token: session.token,
      selectionId: readerActionSelectionId, previous: getArticleState(item, field),
      title: item.title || 'Untitled article',
    };
    const archive = field === 'read' && isSavedItem(item);
    const action = archive ? (target ? 'archive' : 'unarchive') : field === 'read' ? 'mark ' + (target ? 'read' : 'unread') : target ? 'star' : 'unstar';
    const success = archive ? (target ? 'Archived.' : 'Moved back to Unread.')
      : field === 'read' ? 'Marked ' + (target ? 'read.' : 'unread.') : target ? 'Starred.' : 'Unstarred.';
    const isCurrentRequest = () => pendingArticleMutation === request &&
      requestBelongsToCurrentSession(request.generation, request.token);
    const showMessage = (message) => {
      if (isCurrentRequest() && request.selectionId === readerActionSelectionId) {
        readerActionMessage = message;
        renderArticleActions();
      }
    };
    pendingArticleMutation = request;
    showMessage(options?.undo ? 'Undoing article action…' : archive ? (target ? 'Archiving…' : 'Moving back to Unread…') : field === 'read'
      ? 'Marking article ' + (target ? 'read…' : 'unread…') : target ? 'Starring article…' : 'Removing star…');
    renderArticleActions();
    renderMarkAllAsReadAction();
    let activeCollectionChanged = false;
    try {
      const queuedOffline = await sendArticleStateWrite([itemId], field, target, isCurrentRequest, options?.readerOpenedIds);
      if (!isCurrentRequest()) return;
      activeCollectionChanged = applyArticleState(itemId, field, target, !options?.automatic);
      undoArticleMutation = options?.undo ? null : { ...request, action, itemSnapshot: createArticleMetadata(item) };
      let offlineCopyWarning=false;
      if(offlineLibrary&&!queuedOffline)try {const library=offlineLibrary;await library.confirmState(itemId,field==='read'?'set_read':'set_starred',target);if(!isCurrentRequest())return;}catch(error){if(!isCurrentRequest())return;offlineCopyWarning=true;}
      renderArticles();
      renderReader();
      showMessage((options?.undo ? 'Undid ' + options.undo.action + '.' : success)+(queuedOffline?' Saved offline; pending sync.':offlineCopyWarning?' Saved online, but the offline copy could not be updated. Retry offline sync.':''));
      if (field === 'read') {
        try {
          const result = await requestUnreadCounts(true);
          if (!isCurrentRequest()) return;
          if (!isCurrentUnreadCountResult(result) || !Array.isArray(result.payload?.unreadcounts)) {
            throw new Error('Could not refresh unread counts');
          }
          views = buildViews(result.payload.unreadcounts);
          renderFeeds();
          renderMarkAllAsReadAction();
        } catch (_error) {
          showMessage((options?.undo ? 'Undid article action' : success.slice(0, -1)) + ', but could not refresh unread counts.');
        }
      }
    } catch (_error) {
      showMessage(options?.undo ? 'Could not undo. Try again.' : 'Could not ' + action + '. Try again.');
    } finally {
      if (isCurrentRequest()) {
        pendingArticleMutation = null;
        renderArticleActions();
        renderMarkAllAsReadAction();
        if (activeCollectionChanged) void revalidateActiveView({ refreshUnread: false });
        maybeAutoMarkRead();
      }
    }
  }

  // Sends one state change for one or more stories: edit-tag online, or the
  // offline queue when reading offline or when the connection fails and an
  // offline library exists. A server error throws. Resolves to whether the
  // change was queued offline.
  async function sendArticleStateWrite(itemIds, field, target, isCurrentRequest, readerOpenedIds = []) {
    const kind = field === 'read' ? 'set_read' : 'set_starred';
    const queueOffline = async () => { for (const itemId of itemIds) await offlineLibrary.queueMutation(itemId, kind, target); };
    let queuedOffline = false;
    if (isOfflineReading()) {
      await queueOffline();
      queuedOffline = true;
    } else {
      const form = new FormData();
      for (const itemId of itemIds) form.append('i', itemId);
      form.set(target ? 'a' : 'r', 'user/-/state/com.google/' + field);
      if (field === 'read' && target) for (const itemId of readerOpenedIds) form.append('pigeon_opened', itemId);
      let response;
      try { response = await authenticatedFetch('/reader/api/0/edit-tag', { method: 'POST', body: form }); }
      catch (error) {
        if (!offlineLibrary || !isCurrentRequest()) throw error;
        await queueOffline();
        offlineSession = true;
        queuedOffline = true;
      }
      if (response && !response.ok) throw new Error('Article state request failed');
    }
    if (queuedOffline) void updateOfflineStatus();
    return queuedOffline;
  }

  function isCurrentBulkRequest(request) {
    return pendingArticleMutation === request && requestBelongsToCurrentSession(request.generation, request.token);
  }

  function formatArticleCount(count) {
    return count + ' article' + (count === 1 ? '' : 's');
  }

  function showBulkStatus(request, message) {
    if (isCurrentBulkRequest(request) && request.viewId === activeViewId && request.queryKey === getViewQueryKey(activeViewId)) {
      articleQueryStatus.textContent = message+(request.offlineCopyWarning?' Online changes are saved, but offline copies could not be updated. Retry offline sync.':'');
    }
  }

  async function collectBulkArticleIds(request) {
    const collected = [];
    const seenIds = new Set();
    const seenContinuations = new Set();
    let continuation = '';
    if (request.view.kind === 'recommended') {
      const payload = await loadRecommendations(request.view, request.query, request.generation, request.token, articleStateMutationId);
      const all = payload.itemRefs.map(ref => ref.id).filter(id => !request.before || (recommendationDetails.get(id)?.published || 0) * 1000 < Date.parse(request.before));
      const index = all.indexOf(request.selectedItemId);
      if (['above','below'].includes(request.mode) && index < 0) throw new Error('Selected article is no longer in these results.');
      return request.mode === 'above' ? all.slice(0,index) : request.mode === 'below' ? all.slice(index+1) : all;
    }
    // A folder marks what is drawn above or below the story, not the newest-first stream.
    if (request.sectioned && ['above', 'below'].includes(request.mode)) {
      if (!request.drawnSplit) throw new Error('Selected article is no longer shown');
      return request.mode === 'above' ? request.drawnSplit.above : request.drawnSplit.below;
    }
    if (request.query?.length && request.query.length !== 'any' && request.view.kind !== 'saved') {
      if (!['above', 'below'].includes(request.mode)) {
        throw new Error('Bulk mark read is unavailable while filtering by length.');
      }
      const candidates = getWindowCandidateIds();
      const index = candidates.indexOf(request.selectedItemId);
      if (index < 0) throw new Error('Selected article is no longer in these results.');
      return request.mode === 'above' ? candidates.slice(0, index) : candidates.slice(index + 1);
    }
    if (client.isTimeWindowView(request.view) && request.before &&
        new Date(request.before).getTime() <= request.dayBounds.startSeconds * 1000) return [];
    do {
      if (!isCurrentBulkRequest(request)) return [];
      const url = buildBrowserArticlesUrl(request.view, continuation, {
        query: request.query, limit: 100, before: request.before, dayBounds: request.dayBounds,
      });
      const payload = await authenticatedJson(url);
      if (!isCurrentBulkRequest(request)) return [];
      if (!Array.isArray(payload?.itemIds)) throw new Error('Invalid article selection');
      for (const id of payload.itemIds.map(String)) {
        if (!seenIds.has(id)) { seenIds.add(id); collected.push(id); }
      }
      showBulkStatus(request, 'Finding matching articles… ' + collected.length + ' found.');
      continuation = payload.continuation || '';
      if (continuation && seenContinuations.has(continuation)) throw new Error('Repeated article continuation');
      seenContinuations.add(continuation);
    } while (continuation);
    if (request.mode === 'above' || request.mode === 'below') {
      const index = collected.indexOf(request.selectedItemId);
      if (index < 0) throw new Error('Selected article no longer belongs to this query');
      return request.mode === 'above' ? collected.slice(0, index) : collected.slice(index + 1);
    }
    return collected;
  }

  async function snapshotBulkArticleStates(request, ids) {
    const snapshots = [];
    for (let index = 0; index < ids.length; index += client.CONTENT_CHUNK_SIZE) {
      if (!isCurrentBulkRequest(request)) return [];
      const batch = ids.slice(index, index + client.CONTENT_CHUNK_SIZE);
      const form = new FormData();
      for (const id of batch) form.append('i', id);
      const payload = await authenticatedJson('/reader/api/0/stream/items/contents', { method: 'POST', body: form });
      if (!isCurrentBulkRequest(request)) return [];
      if (!Array.isArray(payload?.items)) throw new Error('Invalid article state snapshot');
      const byId = new Map(payload.items.map((item) => [client.normalizeBrowserItemId(String(item.id)), item]));
      for (const id of batch) {
        const item = byId.get(id);
        if (!item || !Array.isArray(item.categories)) throw new Error('Incomplete article state snapshot');
        if (!getArticleState(item, 'read')) snapshots.push({ itemId: id, previous: false,
          manuallyUnread: manuallyUnreadItemIds.has(id), itemSnapshot: createArticleMetadata(item) });
      }
      showBulkStatus(request, 'Checking previous read status… ' + Math.min(index + batch.length, ids.length) + ' of ' + ids.length + '.');
    }
    return snapshots;
  }

  async function refreshBulkUnreadCounts(request) {
    try {
      const result = await requestUnreadCounts(true);
      if (!isCurrentBulkRequest(request)) return;
      if (!isCurrentUnreadCountResult(result) || !Array.isArray(result.payload?.unreadcounts)) throw new Error('Invalid counts');
      views = buildViews(result.payload.unreadcounts);
      renderFeeds();
    } catch (_error) {
      if (isCurrentBulkRequest(request) && request.viewId === activeViewId && request.queryKey === getViewQueryKey(activeViewId)) {
        articleQueryStatus.textContent += ' Could not refresh unread counts.';
      }
    }
  }

  async function writeBulkArticleStates(request, snapshots, target) {
    const attempted = [];
    let saved = 0;
    for (let index = 0; index < snapshots.length; index += client.CONTENT_CHUNK_SIZE) {
      if (!isCurrentBulkRequest(request)) return { attempted, saved, cancelled: true };
      const batch = snapshots.slice(index, index + client.CONTENT_CHUNK_SIZE);
      attempted.push(...batch);
      const keyField = target ? 'mutationId' : 'undoMutationId';
      const mutationId = batch[0][keyField] || crypto.randomUUID();
      for (const item of batch) item[keyField] = mutationId;
      try {
        showBulkStatus(request, (target ? 'Marking read… ' : 'Undoing… ') + saved + ' of ' + snapshots.length + '.');
        const response = await authenticatedFetch('/api/v1/mutations', {
          method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ mutations: [{ id: mutationId, kind: 'set_read_batch', scope: request.scope,
            itemIds: batch.map((item) => item.itemId), value: target }] }),
        });
        if (!response.ok) throw new Error('Bulk read update failed');
        const payload = await response.json();
        const receipt = payload.results?.find((result) => result.mutationId === mutationId);
        if (!receipt || !['applied', 'already_applied'].includes(receipt.status)) throw new Error('Bulk read receipt failed');
        if (!isCurrentBulkRequest(request)) return { attempted, saved, cancelled: true };
        for (const snapshot of batch) {
          applyArticleState(snapshot.itemId, 'read', target,target || snapshot.manuallyUnread || snapshot.itemId === selectedItemId);
          if(offlineLibrary)try {const library=offlineLibrary;await library.confirmState(snapshot.itemId,'set_read',target);if(!isCurrentBulkRequest(request))return {attempted,saved,failed:true};}catch(error){request.offlineCopyWarning=true;}
        }
        saved += batch.length;
        renderArticles();
        renderReader();
        showBulkStatus(request, (target ? 'Marking read… ' : 'Undoing… ') + saved + ' of ' + snapshots.length + '.');
      } catch (_error) {
        return { attempted, saved, failed: true };
      }
    }
    return { attempted, saved, failed: false };
  }

  function createBulkRequest(mode, anchorItemId = selectedItemId, anchorKey = anchorItemId === selectedItemId ? getSelectedCopyKey() : null) {
    const view = getActiveView();
    const folderLayout = getSectionLayout();
    return { kind: 'bulk', field: 'read', mode, scope: mode.startsWith('age-') ? 'older' :
      ['above', 'below', 'all'].includes(mode) ? mode : 'all', view: { ...view }, viewId: activeViewId,
      query: { ...getArticleQuery() }, queryKey: getViewQueryKey(activeViewId), selectedItemId: anchorItemId,
      selectionId: readerActionSelectionId, generation: accountGeneration, token: session.token,
      dayBounds: getArticleQuery().dayBounds || client.getViewDayBounds(view), before: mode.startsWith('age-')
        ? new Date(Date.now() - Number(mode.slice(4)) * 86_400_000).toISOString() : null,
      // A folder (or a feed's day cards) marks the rows drawn above or below the chosen copy of the story.
      sectioned: Boolean(folderLayout),
      drawnSplit: folderLayout && anchorItemId ? splitFolderRowsAt(folderLayout, anchorItemId, anchorKey) : null };
  }

  async function finishBulkRequest(request) {
    if (!isCurrentBulkRequest(request)) return;
    await refreshBulkUnreadCounts(request);
    if (!isCurrentBulkRequest(request)) return;
    pendingArticleMutation = null;
    renderArticleActions();
    renderMarkAllAsReadAction();
    if (request.viewId === activeViewId && request.queryKey === getViewQueryKey(activeViewId)) {
      clearKeptItemIds();
      renderArticles();
      void revalidateActiveView({ refreshUnread: false });
    }
    maybeAutoMarkRead();
  }

  async function markArticleRangeRead(requestedMode, anchorItemId = selectedItemId, anchorKey) {
    // Read It Later archives one item at a time; no bulk mark there.
    if (!getActiveView() || isSavedView() || session.status !== 'authenticated' || pendingArticleMutation) return;
    const mode = requestedMode || articleBulkSelect.value;
    if (!['above', 'below', 'all', 'age-1', 'age-7', 'age-30'].includes(mode) ||
        (['above', 'below'].includes(mode) && !anchorItemId)) return;
    if (isClientLengthFilterActive() && !['above', 'below'].includes(mode)) return;
    const request = anchorKey === undefined ? createBulkRequest(mode, anchorItemId) : createBulkRequest(mode, anchorItemId, anchorKey);
    pendingArticleMutation = request;
    renderArticleActions();
    renderMarkAllAsReadAction();
    try {
      const ids = await collectBulkArticleIds(request);
      if (!isCurrentBulkRequest(request)) return;
      const snapshots = await snapshotBulkArticleStates(request, ids);
      if (!isCurrentBulkRequest(request)) return;
      if (snapshots.length === 0) {
        showBulkStatus(request, 'No unread articles matched this action.');
      } else {
        const result = await writeBulkArticleStates(request, snapshots, true);
        if (!isCurrentBulkRequest(request)) return;
        // Include the failed batch because its server outcome may be unknown.
        // Undo restores its verified previous state as well as confirmed batches.
        undoArticleMutation = { kind: 'bulk', action: 'mark read', title: formatArticleCount(result.attempted.length),
          generation: request.generation, token: request.token, scope: request.scope, snapshots: result.attempted };
        showBulkStatus(request, result.failed
          ? 'Could not finish marking read. ' + result.saved + ' saved changes confirmed. Undo restores all attempted changes.'
          : 'Marked ' + formatArticleCount(result.saved) + ' read. Undo is available.');
      }
    } catch (_error) {
      showBulkStatus(request, 'Could not find or check the matching articles. No read changes were sent.');
    } finally { await finishBulkRequest(request); }
  }

  async function undoBulkArticleMutation(undo) {
    if (pendingArticleMutation || !requestBelongsToCurrentSession(undo.generation, undo.token)) return;
    const request = createBulkRequest('undo');
    request.scope = undo.scope;
    pendingArticleMutation = request;
    renderArticleActions();
    renderMarkAllAsReadAction();
    try {
      const result = await writeBulkArticleStates(request, undo.snapshots, false);
      if (!isCurrentBulkRequest(request)) return;
      if (result.failed) {
        undoArticleMutation = { ...undo, snapshots: undo.snapshots.slice(result.saved) };
        showBulkStatus(request, 'Restored ' + formatArticleCount(result.saved) + '. Could not finish undo; try again.');
      } else {
        undoArticleMutation = null;
        showBulkStatus(request, 'Restored previous read status for ' + formatArticleCount(result.saved) + '.');
      }
    } finally { await finishBulkRequest(request); }
  }

  function normalizeAutoReadPolicy(value) {
    return value === 'opened' || value === 'progress' ? value : 'manual';
  }

  function handleReaderProgress() {
    closeLinkContextMenu(false);
    noteReaderScroll();
    saveReadingPosition();
    maybeAutoMarkRead(true);
  }

  // Saved items ignore the read policy: finishing one (scrolling to its end)
  // archives it. Opening one, or a short page that never scrolls, does not.
  function getAutoReadPolicy(item, fromScroll) {
    if (!isSavedItem(item)) return autoReadPolicy;
    return fromScroll && item.extractionState !== 'pending' && item.extractionState !== 'failed' ? 'end' : 'manual';
  }

  function noteReaderShown() {
    if (selectedItemId && shownReaderItemId !== selectedItemId && articleCache.has(selectedItemId) && isReaderVisible() && isReaderPaneOnScreen() &&
        document.visibilityState !== 'hidden') shownReaderItemId = selectedItemId;
  }

  // Under When opened, moving on from a story (j, k, a click or a window step)
  // counts as having opened it, even when the next story is chosen before its
  // automatic mark could be sent. A story the reader never showed (a list's pick
  // on arrival behind the cards or a phone's list, or a body still loading), one
  // marked unread by hand, or a saved item is left alone.
  function notePassedOverStory(nextItemId) {
    const itemId = selectedItemId, item = loadedItemsById[itemId];
    if (!itemId || itemId === nextItemId || shownReaderItemId !== itemId || !item ||
        getAutoReadPolicy(item, false) !== 'opened' || getArticleState(item, 'read') || manuallyUnreadItemIds.has(itemId) ||
        (pendingArticleMutation?.itemId === itemId && pendingArticleMutation.field === 'read')) return;
    passedOverStories.set(itemId, item);
  }

  // Marks the stories passed over so far in one write. It takes the single
  // article-write slot like any other change, shows no status on the open story
  // and leaves Undo alone; when it finishes, maybeAutoMarkRead runs again.
  function markPassedOverStories() {
    if (pendingArticleMutation || session.status !== 'authenticated' || passedOverStories.size === 0 ||
        (window.navigator?.onLine === false && !offlineLibrary)) return false;
    const itemIds = [];
    for (const [itemId, leftItem] of passedOverStories) {
      if (itemIds.length === client.CONTENT_CHUNK_SIZE) break;
      passedOverStories.delete(itemId);
      const item = loadedItemsById[itemId] || leftItem;
      if (itemId !== selectedItemId && getAutoReadPolicy(item, false) === 'opened' &&
          !getArticleState(item, 'read') && !manuallyUnreadItemIds.has(itemId)) itemIds.push(itemId);
    }
    if (itemIds.length === 0) return false;
    // Not tied to the open list: unread counts refresh without touching its status line.
    const request = { kind: 'passed-over', field: 'read', itemIds, generation: accountGeneration, token: session.token,
      selectionId: null, viewId: null, queryKey: null };
    pendingArticleMutation = request;
    renderArticleActions();
    renderMarkAllAsReadAction();
    void writePassedOverReads(request);
    return true;
  }

  async function writePassedOverReads(request) {
    let activeCollectionChanged = false;
    try {
      const queuedOffline = await sendArticleStateWrite(request.itemIds, 'read', true, () => isCurrentBulkRequest(request),
        takeReaderOpened(request.itemIds));
      if (!isCurrentBulkRequest(request)) return;
      for (const itemId of request.itemIds) {
        if (applyArticleState(itemId, 'read', true, false)) activeCollectionChanged = true;
        // A stale offline copy catches up on the next offline sync.
        if (offlineLibrary && !queuedOffline) try { await offlineLibrary.confirmState(itemId, 'set_read', true); } catch (_error) {}
        if (!isCurrentBulkRequest(request)) return;
      }
      renderArticles();
      renderReader();
    } catch (_error) {
      // Like the open story's automatic mark, a failed one is not retried; the
      // stories stay unread and can be marked by hand.
    }
    if (!isCurrentBulkRequest(request)) return;
    await refreshBulkUnreadCounts(request);
    if (!isCurrentBulkRequest(request)) return;
    pendingArticleMutation = null;
    renderArticleActions();
    renderMarkAllAsReadAction();
    if (activeCollectionChanged) void revalidateActiveView({ refreshUnread: false });
    maybeAutoMarkRead();
  }

  // The tagged subset of stories about to be marked read under When opened.
  function takeReaderOpened(itemIds) {
    const opened = itemIds.filter((itemId) => readerOpenedItemIds.has(itemId));
    for (const itemId of opened) readerOpenedItemIds.delete(itemId);
    return opened;
  }

  function maybeAutoMarkRead(fromScroll = false) {
    noteReaderShown();
    if (markPassedOverStories()) return;
    const policy = getAutoReadPolicy(loadedItemsById[selectedItemId], fromScroll);
    if (policy === 'manual' || pendingArticleMutation ||
        !isReaderVisible() || !isReaderPaneOnScreen() || document.visibilityState === 'hidden' || (window.navigator?.onLine === false && !offlineLibrary) ||
        !articleCache.has(selectedItemId) || readyReaderItemId !== selectedItemId ||
        getArticleState(loadedItemsById[selectedItemId], 'read') || manuallyUnreadItemIds.has(selectedItemId)) return;
    if (policy === 'progress' || policy === 'end') {
      // A restored scroll can be past 60% or at the end of a saved item.
      // Wait for the reader to move before marking it read or archiving it.
      if (restoredReaderScrollTop !== null) return;
      try {
        const frameDocument = readerFrame.contentDocument;
        const height = Math.max(frameDocument?.documentElement?.scrollHeight || 0, frameDocument?.body?.scrollHeight || 0);
        const viewport = readerFrame.contentWindow?.innerHeight || frameDocument?.documentElement?.clientHeight || 0;
        if (!height || !viewport) return;
        if (policy === 'progress' && (readReaderFrameScrollTop() + viewport) / height < 0.6) return;
        if (policy === 'end' && (height <= viewport || readReaderFrameScrollTop() + viewport < height - 48)) return;
      } catch (_error) { return; }
    }
    const attempt = readerActionSelectionId + ':' + policy;
    if (autoReadAttempt === attempt || queuedAutoRead) return;
    const owner = { itemId: selectedItemId, selectionId: readerActionSelectionId, generation: accountGeneration, token: session.token, policy };
    queuedAutoRead = owner;
    const comparison = editorial.beforeRead(loadedItemsById[owner.itemId]?.nativeId);
    (comparison || Promise.resolve()).then(() => {
      if (queuedAutoRead !== owner) return;
      queuedAutoRead = null;
      if (comparison && owner.itemId !== selectedItemId) { maybeAutoMarkRead(); return; }
      if (!requestBelongsToCurrentSession(owner.generation, owner.token) || owner.itemId !== selectedItemId ||
          owner.selectionId !== readerActionSelectionId || manuallyUnreadItemIds.has(owner.itemId) ||
          getAutoReadPolicy(loadedItemsById[owner.itemId], owner.policy === 'end') !== owner.policy || document.visibilityState === 'hidden' || window.navigator?.onLine === false ||
          readyReaderItemId !== owner.itemId || pendingArticleMutation || getArticleState(loadedItemsById[owner.itemId], 'read')) return;
      autoReadAttempt = attempt;
      void mutateArticleState(owner.itemId, 'read', true,
        { automatic: true, readerOpenedIds: owner.policy === 'opened' ? takeReaderOpened([owner.itemId]) : [] });
    });
  }

  function requestUnreadCounts(force = false) {
    const generation = accountGeneration;
    const token = session.token;
    if (!force && inFlightUnreadCountRequest) return inFlightUnreadCountRequest;
    const requestId = ++unreadCountRequestId;
    void refreshWindowUnreadCount('today');
    void refreshWindowUnreadCount('last-7-days');
    const requestPromise = authenticatedJson('/reader/api/0/unread-count')
      .then((payload) => ({ payload, generation, token, requestId }))
      .finally(() => {
        if (inFlightUnreadCountRequest === requestPromise) inFlightUnreadCountRequest = null;
      });
    inFlightUnreadCountRequest = requestPromise;
    return requestPromise;
  }

  // Today's and Last 7 Days' counts come from their own requests (unread-count
  // cannot know the local day), run beside unread-count without delaying it, and
  // patch only their own view. A stored count counts only for the session and
  // local window it was fetched for.
  function refreshWindowUnreadCount(kind) {
    const entry = windowUnreadCounts[kind];
    if (entry.inFlight) {
      entry.stale = true;
      return entry.inFlight;
    }
    const generation = accountGeneration, token = session.token;
    const bounds = client.getViewDayBounds({ kind });
    const params = new URLSearchParams({ stream: 'all', filter: 'unread',
      since: new Date(bounds.startSeconds * 1000).toISOString(), before: new Date(bounds.endSeconds * 1000).toISOString() });
    entry.stale = false;
    entry.inFlight = authenticatedJson('/api/v1/browser/articles/count?' + params.toString())
      .then((payload) => {
        if (!requestBelongsToCurrentSession(generation, token) || !Number.isSafeInteger(payload?.count) || payload.count < 0) return;
        entry.stored = { count: payload.count, start: bounds.startSeconds, generation, token };
        const windowView = views.find((view) => view.kind === kind);
        if (windowView && windowView.unreadCount !== payload.count) {
          windowView.unreadCount = payload.count;
          renderFeeds();
        }
      })
      .catch(() => {})
      .finally(() => {
        entry.inFlight = null;
        if (entry.stale && requestBelongsToCurrentSession(generation, token)) void refreshWindowUnreadCount(kind);
      });
    return entry.inFlight;
  }

  function currentWindowUnreadCount(kind) {
    const stored = windowUnreadCounts[kind].stored;
    return stored && stored.start === client.getViewDayBounds({ kind }).startSeconds &&
      requestBelongsToCurrentSession(stored.generation, stored.token) ? stored.count : 0;
  }

  function buildViews(unreadcounts) {
    return client.buildFeedViews(subscriptions, unreadcounts, currentWindowUnreadCount('today'), currentWindowUnreadCount('last-7-days'),
      currentForYouUnreadCount()).concat(editorial.views);
  }

  function ownsForYouPool() {
    return Boolean(forYouPool) && requestBelongsToCurrentSession(forYouPool.generation, forYouPool.token);
  }

  // Null until this session has a pool; stories hidden from For You in this page do not count.
  function currentForYouUnreadCount() {
    if (!ownsForYouPool()) return null;
    let count = 0;
    for (const [itemId, read] of forYouPool.read) if (!read && !recommendationExclusions.has(itemId)) count += 1;
    return count;
  }

  // Patches For You's sidebar number without rebuilding the other counts.
  function renderForYouCount() {
    const view = views.find((candidate) => candidate.kind === 'recommended');
    const count = currentForYouUnreadCount();
    const next = count === null ? -1 : count;
    if (!view || view.unreadCount === next) return;
    view.unreadCount = next;
    renderFeeds();
  }

  function beginForYouPoolLoad(generation, token, version) {
    const load = { sequence: ++forYouPoolSequence, version, epoch: recommendationEpoch, generation, token };
    forYouPoolLoads.add(load);
    return load;
  }

  // With no load out, only pool stories need their read versions.
  function endForYouPoolLoad(load) {
    forYouPoolLoads.delete(load);
    if (forYouPoolLoads.size) return;
    for (const itemId of forYouReadVersions.keys()) if (!forYouPool?.read.has(itemId)) forYouReadVersions.delete(itemId);
  }

  // The server's flag, unless this page changed the story after the load left.
  function forYouReadState(itemId, serverRead, loadVersion) {
    const local = forYouReadVersions.get(itemId);
    return local && local.version > loadVersion ? local.read : serverRead;
  }

  // Keeps only the newest load's answer, and none from before a topic change.
  // An answer from before a mute is kept as stale, so the next one replaces it.
  function storeForYouPool(readStates, load) {
    if (!requestBelongsToCurrentSession(load.generation, load.token) || load.epoch !== recommendationEpoch ||
        (ownsForYouPool() && forYouPool.sequence > load.sequence)) return;
    forYouPool = { read: new Map(readStates), generation: load.generation, token: load.token, sequence: load.sequence,
      fetchedAt: load.sequence > forYouPoolStaleThrough ? Date.now() : 0 };
    renderForYouCount();
  }

  // After a topic change or a mute, loads already out answer for the old
  // ranking: let a new background request start (For You reloads itself).
  function markForYouPoolStale() {
    if (forYouPool) forYouPool.fetchedAt = 0;
    forYouPoolStaleThrough = forYouPoolSequence;
    forYouPoolRequest = null; forYouPoolRetryAt = 0;
    if (activeViewId !== 'for-you') scheduleForYouPoolRefresh();
  }

  let forYouCountRenderQueued = false;
  function recordForYouReadState(itemId, read) {
    if (!ownsForYouPool() || !forYouPool.read.has(itemId) || forYouPool.read.get(itemId) === read) return;
    forYouPool.read.set(itemId, read);
    if (forYouCountRenderQueued) return;
    forYouCountRenderQueued = true;
    Promise.resolve().then(() => { forYouCountRenderQueued = false; renderForYouCount(); });
  }

  function isForYouPoolFresh() {
    return ownsForYouPool() && Date.now() - forYouPool.fetchedAt < FOR_YOU_POOL_MAX_AGE_MS;
  }

  function scheduleForYouPoolRefresh() {
    if (forYouPoolTimer || forYouPoolRequest || isForYouPoolFresh() || session.status !== 'authenticated' ||
        Date.now() < forYouPoolRetryAt) return;
    forYouPoolTimer = setTimeout(() => { forYouPoolTimer = null; void refreshForYouPool(); }, FOR_YOU_POOL_DELAY_MS);
  }

  // The background pool request. For You's own list stores the pool when it
  // loads, so an open For You (or a fresh pool) needs none.
  async function refreshForYouPool() {
    if (forYouPoolRequest || isForYouPoolFresh() || session.status !== 'authenticated' || !session.token ||
        Date.now() < forYouPoolRetryAt || activeViewId === 'for-you' || isOfflineReading() ||
        window.navigator?.onLine === false || document.visibilityState === 'hidden') return;
    const load = beginForYouPoolLoad(accountGeneration, session.token, articleStateMutationId);
    const request = authenticatedJson('/api/v1/recommendations?' + new URLSearchParams({ view: 'for-you', limit: '100', content: 'none' }));
    forYouPoolRequest = request;
    try {
      const payload = await request;
      if (!Array.isArray(payload?.items)) throw new Error('Invalid recommendation response');
      const readStates = [];
      for (const entry of payload.items) {
        const itemId = client.normalizeBrowserItemId(String(entry?.readerId || ''));
        if (itemId) readStates.push([itemId, forYouReadState(itemId, entry.isRead === true, load.version)]);
      }
      storeForYouPool(readStates, load);
    } catch (_error) {
      // Keep the last number and wait a minute before asking again in the
      // background; For You itself still loads at once. A request a topic
      // change or sign-out let go of sets no wait.
      if (forYouPoolRequest === request) forYouPoolRetryAt = Date.now() + FOR_YOU_POOL_RETRY_MS;
    } finally {
      endForYouPoolLoad(load);
      if (forYouPoolRequest === request) forYouPoolRequest = null;
    }
  }

  function isCurrentUnreadCountResult(result) {
    return result.requestId === unreadCountRequestId &&
      requestBelongsToCurrentSession(result.generation, result.token);
  }

  async function refreshUnreadCounts(force = false) {
    try {
      const result = await requestUnreadCounts(force);
      if (!isCurrentUnreadCountResult(result)) return;
      views = buildViews(result.payload.unreadcounts || []);
      renderFeeds();
    } catch (_error) {
      // Retain existing counts when their refresh fails; membership has its own error state.
    }
  }

  function loadSubscriptionsAndUnreadCounts(options) {
    const generation = accountGeneration;
    const token = session.token;
    if (!token || session.status !== 'authenticated') return Promise.resolve(false);
    if (!options?.forceUnread && inFlightNavigationRequest?.generation === generation &&
        inFlightNavigationRequest.token === token) {
      return inFlightNavigationRequest.promise;
    }
    const promise = performNavigationLoad(options).finally(() => {
      if (inFlightNavigationRequest?.promise === promise) inFlightNavigationRequest = null;
    });
    inFlightNavigationRequest = { generation, token, promise };
    return promise;
  }

  async function performNavigationLoad(options) {
    const generation = accountGeneration;
    const token = session.token;
    if (!token || session.status !== 'authenticated') {
      return false;
    }
    feedsStatus.textContent = 'Loading feeds…';

    try {
      const [subscriptionPayload, unreadResult] = await Promise.all([
        authenticatedJson('/reader/api/0/subscription/list'),
        requestUnreadCounts(Boolean(options?.forceUnread)),
      ]);
      if (!requestBelongsToCurrentSession(generation, token) || !isCurrentUnreadCountResult(unreadResult)) {
        return false;
      }
      if (!Array.isArray(subscriptionPayload?.subscriptions) || !Array.isArray(unreadResult.payload?.unreadcounts)) {
        throw new Error('Invalid navigation response');
      }
      subscriptions = subscriptionPayload.subscriptions;
      views = buildViews(unreadResult.payload.unreadcounts);
      const validViewIds = new Set(views.map((view) => view.id));
      viewStates = new Map([...viewStates].filter(([_key, state]) => validViewIds.has(state.viewId)));
      pruneExpandedFolders();
      if (!views.some((view) => view.id === activeViewId)) {
        activeViewId = 'all';
      }
      renderFeeds();
      if (!options?.savedNavigation || !editorial.isView(activeViewId)) await loadActiveView({ refreshUnread: false });
      if (!requestBelongsToCurrentSession(generation, token)) {
        return false;
      }
      scheduleForYouPoolRefresh();
      if(notificationPanel)void notificationPanel.refresh();
      return true;
    } catch (_error) {
      if (requestBelongsToCurrentSession(generation, token)) {
        feedsStatus.textContent = 'Could not load feeds.';
      }
      return false;
    }
  }

  async function selectView(viewId) {
    heldReaderArticle = null;
    cardsOpenedStory = null;
    frontPagePins = null;
    clearKeptItemIds();
    articleQueryStatus.textContent = '';
    // Opening any list leaves Home. Another view is drawn by loadActiveView, so
    // the list under Home is never shown on the way.
    if (cardsHomeShown) {
      cardsHomeShown = false;
      setMobilePane('stream', true);
      if (viewId === activeViewId) {
        renderFeeds();
        renderArticles();
      }
    }
    if (viewId === activeViewId) {
      void revalidateActiveView({ explicit: true });
      return;
    }

    notePassedOverStory(null);
    const nextView = views.find((view) => view.id === viewId) || null;
    if (nextView && nextView.parentId) {
      expandedFolderIds.add(nextView.parentId);
    }

    saveActiveViewState();
    activeViewId = viewId;
    await loadActiveView();
  }

  async function selectArticle(itemId, options) {
    editorialOpenId++;
    if (!getVisibleItemIds().includes(itemId)) {
      return;
    }

    heldReaderArticle = null;
    notePassedOverStory(itemId);
    noteCardChosen(itemId);
    noteCardsStoryOpened(itemId);
    selectedItemId = itemId;
    selectedCopy = options?.sectionKey ? { itemId, key: options.sectionKey } : null;
    keyboardRevealSelection = options?.keyboard ? { itemId, viewId: activeViewId, generation: accountGeneration } : null;
    saveActiveViewState();
    renderArticles();
    renderReader();
    noteArticleOpened(itemId, Boolean(options?.keyboard));
    noteReaderShown();
    saveActiveViewState();
    if (!articleCache.has(itemId)) {
      await loadContentChunk(itemId, activeViewRequestId);
    } else if (inFlightContentIds.length === 0 && !isLoadingItemIdsPage) {
      keyboardRevealSelection = null;
    }
  }

  async function restoreOrBootstrapReader() {
    const generation=accountGeneration,token=session.token;
    if (readingTools) void loadReadingIdentity().catch(() => {});
    if(window.PigeonOffline)try{await openOfflineLibrary(true);}catch(error){if(requestBelongsToCurrentSession(generation,token))offlineStatus.textContent=error.message;}
    if(!requestBelongsToCurrentSession(generation,token))return;
    renderFeeds();
    renderArticles();
    renderReader();
    await loadSubscriptionsAndUnreadCounts();
    void updateOfflineStatus();
    prepareNotificationAction();
  }

  async function login(password) {
    const attemptId = ++activeLoginAttemptId;
    const form = new FormData();
    form.set('Passwd', password);
    form.set('remember', rememberInput.checked ? '1' : '0');

    let response;
    try {
      response = await fetch('/app/session/login', {
        method: 'POST',
        headers: { 'X-Pigeon-Client': client.PIGEON_CLIENT_ID },
        body: form,
      });
    } catch (_error) {
      if (attemptId !== activeLoginAttemptId) return false;
      if(window.PigeonOffline)try {
        const token=await sha256Hex(password);if(attemptId!==activeLoginAttemptId)return false;
        beginAuthenticatedSession(token);const library=await openOfflineLibrary(true);if(attemptId!==activeLoginAttemptId)return false;
        if(library){offlineSession=true;cancelPendingValidation();setStoredToken(token,null);setLoggedIn();void restoreOrBootstrapReader();return true;}
      }catch(_){}
      if(attemptId!==activeLoginAttemptId)return false;
      setLoggedOut('Could not reach the server.');
      return false;
    }

    if (attemptId !== activeLoginAttemptId) return false;
    if (!response.ok) {
      setLoggedOut('Incorrect password.');
      return false;
    }

    let started;
    try {
      started = await readStartedSession(response);
    } catch (_error) {
      if (attemptId !== activeLoginAttemptId) return false;
      setLoggedOut('Could not reach the server.');
      return false;
    }
    if (attemptId !== activeLoginAttemptId) return false;
    if (!started) {
      setLoggedOut('Could not start a session.');
      return false;
    }

    startSession(started);
    return true;
  }

  // /app/session/login and /app/session/restore answer { token, accountHash, expiresAt }.
  async function readStartedSession(response) {
    const body = await response.json().catch(() => null);
    if (!body || typeof body.token !== 'string' || !body.token) return null;
    return { token: body.token, accountHash: typeof body.accountHash === 'string' && body.accountHash ? body.accountHash : null };
  }

  function startSession(started) {
    beginAuthenticatedSession(started.token, started.accountHash);
    cancelPendingValidation();
    setStoredToken(started.token, started.accountHash);
    setLoggedIn();
    void restoreOrBootstrapReader();
  }

  // "Keep me signed in" left an HttpOnly cookie that only the session routes can read. Trade it
  // for a token; with no cookie, an expired one or no network, the login screen simply stays.
  // A sign-in attempt (or any sign-out) moves activeLoginAttemptId on, so a late answer is dropped.
  async function restoreRememberedSession() {
    const attemptId = activeLoginAttemptId;
    let started = null;
    try {
      const response = await fetch('/app/session/restore', { method: 'POST', headers: { 'X-Pigeon-Client': client.PIGEON_CLIENT_ID } });
      if (response.ok) started = await readStartedSession(response);
    } catch (_error) {
      started = null;
    }
    if (attemptId !== activeLoginAttemptId || !started) return false;
    startSession(started);
    return true;
  }

  // A token can expire while the page stays open (another tab may have rolled the cookie since).
  // Try the cookie once a minute at most, so a server that keeps refusing cannot loop.
  let lastSessionRenewalAt = -Infinity;
  function expireSession() {
    setLoggedOut('Session expired.');
    if (Date.now() - lastSessionRenewalAt < 60000) return;
    lastSessionRenewalAt = Date.now();
    void restoreRememberedSession();
  }

  function forgetRememberedSession() {
    try {
      void fetch('/app/session/logout', { method: 'POST', keepalive: true, headers: { 'X-Pigeon-Client': client.PIGEON_CLIENT_ID } }).catch(() => {});
    } catch (_error) {
      // The cookie expires on its own; signing out here must not depend on the network.
    }
  }

  loginForm.addEventListener('submit', async (event) => {
    event.preventDefault();
    const ok = await login(passwordInput.value);
    if (ok) {
      passwordInput.value = '';
    }
  });

  logoutButton.addEventListener('click', () => {
    forgetRememberedSession();
    setLoggedOut('');
  });

  clearSessionButton.addEventListener('click', () => {
    forgetRememberedSession();
    setLoggedOut('Saved session cleared. Sign in again.');
    passwordInput.focus();
  });

  themeToggleButton.addEventListener('click', () => {
    const nextTheme = theme === 'dark' ? 'light' : 'dark';
    setStoredTheme(nextTheme);
    applyTheme(nextTheme);
    renderArticles();
    renderReader();
  });

  appThemeSelect.addEventListener('change', () => {
    const choice = appThemeSelect.value;
    if (choice === 'dark' || choice === 'light') {
      setStoredTheme(choice);
      applyTheme(choice);
    } else {
      clearStoredTheme();
      applyTheme(getSystemTheme());
    }
    renderArticles();
    renderReader();
  });

  articleListModeButton.addEventListener('click', () => {
    const nextMode = articleListMode === 'titles' ? 'preview' : 'titles';
    applyArticleListMode(nextMode);
    setStoredArticleListMode(nextMode);
  });

  settingsButton.addEventListener('click', () => {
    closeLibraryPanel();
    const isHidden = settingsPanel.classList.toggle('hidden');
    if (!isHidden) {mountPersonalization();mountNotifications();void updateOfflineStatus();}
    if (!isHidden && !statusLoaded) {
      void loadStatus();
    }
  });

  closeSettingsButton.addEventListener('click', () => {
    settingsPanel.classList.add('hidden');
  });

  function closeLibraryPanel() {
    libraryPanelRequestId += 1;
    if (libraryController) libraryController.destroy();
    libraryController = null;
    libraryPanel.classList.add('hidden');
    libraryButton.setAttribute('aria-expanded', 'false');
  }

  async function openLibraryPanel() {
    if (!isReaderVisible()) return;
    if (!libraryPanel.classList.contains('hidden')) { closeLibraryPanel(); return; }
    const requestId = ++libraryPanelRequestId;
    const generation = accountGeneration;
    const token = session.token;
    const isCurrent = () => requestId === libraryPanelRequestId && requestBelongsToCurrentSession(generation, token);
    libraryPanel.classList.remove('hidden');
    libraryButton.setAttribute('aria-expanded', 'true');
    settingsPanel.classList.add('hidden');
    libraryContent.textContent = 'Loading library…';
    libraryPanel.focus();
    const refreshed = await loadSubscriptionsAndUnreadCounts({ forceUnread: true });
    if (!isCurrent()) return;
    if (!refreshed || !window.__PIGEON_LIBRARY_MANAGEMENT__) {
      libraryContent.textContent = 'Could not load library. Close and try again.';
      return;
    }
    libraryController = window.__PIGEON_LIBRARY_MANAGEMENT__.mount({
      container: libraryContent,
      authenticatedFetch: async (input, init) => {
        if (!isCurrent()) throw new Error('Library session changed.');
        return authenticatedFetch(input, init);
      },
      authenticatedJson: async (input, init) => {
        if (!isCurrent()) throw new Error('Library session changed.');
        try { return await authenticatedJson(input, init); }
        finally {
          const mutatesLibrary = (init?.method && init.method !== 'GET') || String(input).startsWith('/reader/api/0/subscription/quickadd?');
          if (!isCurrent() && requestBelongsToCurrentSession(generation, token) && mutatesLibrary) {
            void loadSubscriptionsAndUnreadCounts({ forceUnread: true });
          }
        }
      },
      onFolderRenamed: (oldName, newName) => {
        if (!isCurrent()) return;
        const oldId = 'user/-/label/' + oldName; const newId = 'user/-/label/' + newName;
        if (activeViewId === oldId) activeViewId = newId;
        if (expandedFolderIds.delete(oldId)) expandedFolderIds.add(newId);
        for (const state of viewStates.values()) if (state.viewId === oldId) {
          state.viewId = newId; state.queryKey = JSON.stringify([newId, state.query]);
          viewStates.set(state.queryKey, state);
        }
        if (heldReaderArticle?.viewId === oldId) {heldReaderArticle.viewId = newId;try {heldReaderArticle.queryKey=JSON.stringify([newId,JSON.parse(heldReaderArticle.queryKey)[1]]);}catch(_){heldReaderArticle=null;}}
      },
      getSubscriptions: getFeedSubscriptions,
      getSessionIdentity: () => accountGeneration + ':' + session.token,
      refreshLibrary: async () => {
        if (!isCurrent()) throw new Error('Library session changed.');
        const refreshed = await loadSubscriptionsAndUnreadCounts({ forceUnread: true });
        if (!isCurrent()) throw new Error('Library session changed.');
        if (!refreshed) throw new Error('Could not refresh library. Confirmed changes are still saved.');
      },
    });
  }

  libraryButton.addEventListener('click', () => { void openLibraryPanel(); });
  closeLibraryButton.addEventListener('click', () => { closeLibraryPanel(); libraryButton.focus(); });

  openOriginalButton.addEventListener('click', () => {
    const href = openOriginalButton.getAttribute('data-href');
    if (!href || openOriginalButton.disabled || typeof window.open !== 'function') {
      return;
    }
    noteOutboundLink(href);
    window.open(href, '_blank', 'noopener');
  });

  markAllAsReadButton.addEventListener('click', () => {
    void markAllAsRead();
  });
  linkSaveButton.addEventListener('click', () => { runLinkContextAction('save'); });
  linkOpenButton.addEventListener('click', () => { runLinkContextAction('open'); });
  linkCopyButton.addEventListener('click', () => { runLinkContextAction('copy'); });
  copyLinkButton.addEventListener('click', () => { void copyLinkWithToast(loadedItemsById[selectedItemId]?.alternate?.[0]?.href); });
  removeSavedButton.addEventListener('click', () => { void removeSelectedSavedItem(); });
  savedOpenOriginalButton.addEventListener('click', () => {
    const href = loadedItemsById[selectedItemId]?.alternate?.[0]?.href;
    noteOutboundLink(href);
    openInNewTab(href);
  });
  savedRetryButton.addEventListener('click', () => {
    const itemId = selectedItemId;
    if (!isSavedItem(loadedItemsById[itemId]) || savedExtractionJobs.has(itemId)) return;
    void extractSavedItem(itemId);
    renderReader();
  });
  savedStatusUnreadButton.addEventListener('click', () => { void changeSavedFilters({ status: 'unread' }); });
  savedStatusArchiveButton.addEventListener('click', () => { void changeSavedFilters({ status: 'archive' }); });
  savedKindFilter.addEventListener('change', () => { void changeSavedFilters({ kind: savedKindFilter.value }); });
  savedLengthFilter.addEventListener('change', () => { void changeSavedFilters({ length: savedLengthFilter.value }); });
  savedSortSelect.addEventListener('change', () => { void changeSavedFilters({ sort: savedSortSelect.value }); });
  markUnreadButton.addEventListener('click', () => {
    void toggleSelectedArticleState('read');
  });
  searchButton.addEventListener('click', () => {
    const isOpen = articleQueryControls.classList.contains('is-searching');
    if (isOpen && !articleSearchQuery) {
      setSearchOpen(false);
      return;
    }
    setSearchOpen(true);
    articleSearchInput.focus();
  });
  articleQueryForm.addEventListener('submit', (event) => { event.preventDefault(); void changeArticleQuery(); });
  clearArticleSearchButton.addEventListener('click', () => { articleSearchInput.value = ''; setSearchOpen(false); void changeArticleQuery(); });
  articleReadFilterSelect.addEventListener('change', () => { void changeArticleQuery(); });
  if (articleKindFilterSelect) articleKindFilterSelect.addEventListener('change', () => { void changeArticleQuery(); });
  if (articleLengthFilterSelect) articleLengthFilterSelect.addEventListener('change', () => { void changeArticleQuery(); });
  if (clearArticleFiltersButton) clearArticleFiltersButton.addEventListener('click', () => { void clearArticleTimeBoxFilters(); });
  articleSortSelect.addEventListener('change', () => { void changeArticleQuery(); });
  articleBulkSelect.addEventListener('change', renderArticleQueryControls);
  articleBulkButton.addEventListener('click', () => { void markArticleRangeRead(); });
  contextMarkAboveButton.addEventListener('click', () => { runArticleContextAction('above'); });
  contextMarkBelowButton.addEventListener('click', () => { runArticleContextAction('below'); });
  // Like a native menu it holds wheel scrolling while open (see openArticleContextMenu) rather
  // than closing on scroll: trackpad momentum delivers scroll events after it has opened.
  // A late native contextmenu (Windows fires one on the Menu key's keyup) must not stack on it.
  articleContextMenu.addEventListener('contextmenu', (event) => { event.preventDefault(); });
  starArticleButton.addEventListener('click', () => {
    void toggleSelectedArticleState('starred');
  });
  undoArticleButton.addEventListener('click', () => {
    void undoLastArticleMutation();
  });
  showReadingTimeCheckbox.addEventListener('change', () => {
    showReadingTime = showReadingTimeCheckbox.checked === true;
    if (localReadingSettings) localReadingSettings.time = showReadingTime;
    queueReaderEdit('showReadingTime', showReadingTime);
    try {
      window.localStorage.setItem(showReadingTimeStorageKey, showReadingTime ? '1' : '0');
      readingPreferenceStatus.textContent = 'Reading preference saved.';
    } catch (_error) {
      readingPreferenceStatus.textContent = 'Preference changed for this visit, but could not be saved.';
    }
    renderArticles();
    renderReader();
  });
  autoReadSelect.addEventListener('change', () => {
    autoReadPolicy = normalizeAutoReadPolicy(autoReadSelect.value);
    if (localReadingSettings) localReadingSettings.policy = autoReadPolicy;
    queueReaderEdit('markRead', autoReadPolicy);
    autoReadSelect.value = autoReadPolicy;
    autoReadAttempt = '';
    passedOverStories.clear();
    readerOpenedItemIds.clear();
    try {
      window.localStorage.setItem(autoReadStorageKey, autoReadPolicy);
      readingPreferenceStatus.textContent = 'Reading preference saved.';
    } catch (_error) {
      readingPreferenceStatus.textContent = 'Preference changed for this visit, but could not be saved.';
    }
    maybeAutoMarkRead();
  });
  articleNewerButton.addEventListener('click', () => { moveArticleWindow(-1); });
  articleOlderButton.addEventListener('click', () => { moveArticleWindow(1); });
  loadMoreButton.addEventListener('click', () => {
    if (inFlightContentIds.length > 0 || isLoadingItemIdsPage) {
      return;
    }
    const activeState = getViewState(activeViewId, false);
    if (activeState) activeState.lengthAutoPages = 0;
    if (createPendingContentPlan(selectedItemId).length > 0) {
      void loadContentChunk(selectedItemId, activeViewRequestId);
      return;
    }
    void loadNextItemIdsPage(activeViewRequestId);
  });

  readerFrame.addEventListener('load', handleReaderFrameLoad);

  function setSearchOpen(isOpen) {
    articleQueryControls.classList.toggle('is-searching', isOpen);
    searchButton.setAttribute('aria-expanded', isOpen ? 'true' : 'false');
  }

  function setMobilePane(pane, moveFocus) {
    if (pane !== 'reader') editorialOpenId++;
    const previousPane = readerGrid.getAttribute('data-mobile-pane');
    readerGrid.setAttribute('data-mobile-pane', pane);
    if (!moveFocus) return;
    const narrow = isNarrowWindow();
    // Cards also swaps the cards and the story in one place on a wide page. That
    // hides focus only when it was in the page; a sidebar row keeps it.
    const focusInPage = !document.activeElement || document.activeElement === document.body || isFocusWithin([articlesPanel, readerPanel]);
    const cardsSwap = isCardsLook() && (pane === 'reader') !== (previousPane === 'reader') && focusInPage;
    if (!narrow && !cardsSwap) return;
    // The pane that held focus is now display:none; hand focus to the pane that replaced it.
    const findActive = (root, selector) => (root && typeof root.querySelector === 'function' ? root.querySelector(selector) : null);
    const feedsPanel = document.getElementById('feeds-panel');
    const target = pane === 'reader'
      ? readerTitle
      : pane === 'sidebar'
        ? findActive(feedsPanel, '.list-button.is-active') || findActive(feedsPanel, '.list-button') || sidebarUnreadFilterButton
        : findActive(articlesList, '.article-card.is-active') || articlesHeading;
    if (target && typeof target.focus === 'function') target.focus();
  }

  function setReaderEmpty(isEmpty) {
    readerCopy.classList.toggle('is-empty', isEmpty);
    readerScroll.classList.toggle('is-empty', isEmpty);
  }

  function closePopoverMenus(except) {
    closeArticleContextMenu(false);
    closeLinkContextMenu(false);
    for (const menu of popoverMenus) {
      if (menu && menu !== except && menu.open) menu.open = false;
    }
  }

  // Right-click on a list row: bulk-mark around that row without opening it.
  function openArticleContextMenu(itemId, row, event, sectionKey = null) {
    closePopoverMenus(null);
    // Its only actions are bulk marks, which Read It Later does not offer.
    if (isSavedView() || !getWindowCandidateIds().includes(itemId)) return;
    if (typeof event?.preventDefault === 'function') event.preventDefault();
    articleContextTarget = { itemId, sectionKey, viewId: activeViewId, queryKey: getViewQueryKey(activeViewId), generation: accountGeneration };
    refreshArticleContextMenu();
    // The context-menu key and Shift+F10 report no pointer position; anchor to the row instead.
    let left = Number(event?.clientX) || 0;
    let top = Number(event?.clientY) || 0;
    let flipTop = top;
    if (!left && !top && typeof row.getBoundingClientRect === 'function') {
      const rowRect = row.getBoundingClientRect();
      left = rowRect.left + 16;
      top = rowRect.bottom;
      flipTop = rowRect.top;
    }
    articleContextMenu.style.setProperty('left', left + 'px');
    articleContextMenu.style.setProperty('top', top + 'px');
    articleContextMenu.classList.remove('hidden');
    document.addEventListener('wheel', holdScrollUnderArticleContextMenu, { passive: false });
    const rect = typeof articleContextMenu.getBoundingClientRect === 'function' ? articleContextMenu.getBoundingClientRect() : null;
    const viewportWidth = window.innerWidth || 0;
    const viewportHeight = window.innerHeight || 0;
    if (rect && viewportWidth && left + rect.width > viewportWidth - 8) articleContextMenu.style.setProperty('left', Math.max(8, viewportWidth - rect.width - 8) + 'px');
    // Flip above the pointer, or above the row when opened from the keyboard, so the row stays visible.
    if (rect && viewportHeight && top + rect.height > viewportHeight - 8) articleContextMenu.style.setProperty('top', Math.max(8, flipTop - rect.height) + 'px');
    getEnabledContextMenuItems()[0]?.focus();
  }

  // Runs on open and on every list or action render, so the items follow pending writes and new rows.
  function refreshArticleContextMenu() {
    if (!articleContextTarget) return;
    // In a folder only drawn rows count, above or below the copy the menu is on.
    const folderLayout = getSectionLayout();
    const split = folderLayout ? splitFolderRowsAt(folderLayout, articleContextTarget.itemId, articleContextTarget.sectionKey) : null;
    const candidates = folderLayout ? null : getWindowCandidateIds();
    const index = candidates ? candidates.indexOf(articleContextTarget.itemId) : split ? 0 : -1;
    if (index < 0 || articleContextTarget.viewId !== activeViewId || articleContextTarget.generation !== accountGeneration) {
      closeArticleContextMenu(false);
      return;
    }
    const unavailable = isOfflineReading() || session.status !== 'authenticated' || !getActiveView() || Boolean(pendingArticleMutation);
    if (split) {
      contextMarkAboveButton.disabled = unavailable || split.above.length === 0;
      contextMarkBelowButton.disabled = unavailable || split.below.length === 0;
      return;
    }
    const moreBelow = Boolean(nextItemIdsContinuation) && !hasReachedWindowBoundary();
    contextMarkAboveButton.disabled = unavailable || index === 0;
    contextMarkBelowButton.disabled = unavailable || (index === candidates.length - 1 && !moreBelow);
  }

  function holdScrollUnderArticleContextMenu(event) {
    if (typeof event.preventDefault === 'function') event.preventDefault();
  }

  function getEnabledContextMenuItems() {
    return [contextMarkAboveButton, contextMarkBelowButton].filter((item) => !item.disabled);
  }

  function isArticleContextMenuOpen() {
    return Boolean(articleContextTarget);
  }

  // The row of a story; in a folder, the copy under sectionKey when drawn.
  function findArticleRowButton(itemId, sectionKey = null) {
    const rows = getArticleRowItems();
    if (sectionKey) {
      for (const listItem of rows) {
        if (listItem.getAttribute?.('data-row-key') === sectionKey + ':' + itemId) return listItem.children[0] || null;
      }
    }
    for (const listItem of rows) {
      const button = listItem.children[0];
      if (button?.getAttribute('data-item-id') === itemId) return button;
    }
    return null;
  }

  function closeArticleContextMenu(restoreFocus) {
    if (!articleContextTarget) return;
    const { itemId, sectionKey } = articleContextTarget;
    articleContextTarget = null;
    articleContextMenu.classList.add('hidden');
    document.removeEventListener('wheel', holdScrollUnderArticleContextMenu, { passive: false });
    // Rows are rebuilt on every render, so look the row up again by id.
    if (restoreFocus) findArticleRowButton(itemId, sectionKey)?.focus();
  }

  function handleArticleContextMenuKeydown(event) {
    const focusedItem = getEnabledContextMenuItems().includes(document.activeElement);
    if (event.key === 'Escape' || event.key === 'Tab') {
      closeArticleContextMenu(true);
    } else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      const items = getEnabledContextMenuItems();
      if (items.length === 0) return true;
      const current = items.indexOf(document.activeElement);
      const step = event.key === 'ArrowDown' ? 1 : -1;
      items[(current + step + items.length) % items.length].focus();
    } else if ((event.key === 'Enter' || event.key === ' ') && !focusedItem) {
      // Nothing in the menu has focus (both items disabled), so the key would reach the row and open it.
      closeArticleContextMenu(true);
    } else {
      // Enter and Space activate the focused item as a click; modifiers start a shortcut.
      if (!['Enter', ' ', 'Shift', 'Control', 'Alt', 'Meta'].includes(event.key)) closeArticleContextMenu(false);
      return false;
    }
    if (typeof event.preventDefault === 'function') event.preventDefault();
    return true;
  }

  function runArticleContextAction(mode) {
    const target = articleContextTarget;
    closeArticleContextMenu(true);
    if (!target || target.generation !== accountGeneration || target.viewId !== activeViewId ||
        target.queryKey !== getViewQueryKey(activeViewId) || !getWindowCandidateIds().includes(target.itemId)) return;
    void markArticleRangeRead(mode, target.itemId, target.sectionKey ?? null);
  }

  function applySidebarCollapsed(isCollapsed) {
    readerGrid.classList.toggle('is-sidebar-collapsed', isCollapsed);
    if (canApplyColumnWidths()) applyStoredColumnWidths();
    for (const toggle of [sidebarToggleButton, pageSidebarToggleButton]) {
      toggle.setAttribute('aria-expanded', isCollapsed ? 'false' : 'true');
      toggle.setAttribute('title', isCollapsed ? 'Show sidebar' : 'Hide sidebar');
    }
  }

  function getStoredSidebarCollapsed() {
    try {
      return window.localStorage.getItem(sidebarCollapsedStorageKey) === 'true';
    } catch (_error) {
      return false;
    }
  }

  function toggleSidebar() {
    const isCollapsed = !readerGrid.classList.contains('is-sidebar-collapsed');
    applySidebarCollapsed(isCollapsed);
    try {
      window.localStorage.setItem(sidebarCollapsedStorageKey, isCollapsed ? 'true' : 'false');
    } catch (_error) {}
  }
  sidebarToggleButton.addEventListener('click', toggleSidebar);
  // Cards hides the reader's toolbar under the cards, so the page has its own toggle.
  pageSidebarToggleButton.addEventListener('click', toggleSidebar);
  streamBackButton.addEventListener('click', () => { setMobilePane('sidebar', true); });
  readerBackButton.addEventListener('click', () => {
    if (isCardsLook()) returnToCards();
    else setMobilePane('stream', true);
  });
  lookToggleButton.addEventListener('click', () => { changeLook(isCardsLook() ? 'reeder' : 'cards'); });
  lookSelect.addEventListener('change', () => { changeLook(lookSelect.value); });
  if (sidebarUnreadFilterButton) {
    sidebarUnreadFilterButton.addEventListener('click', () => {
      changeSidebarFilter(isUnreadFilterActive() ? 'all' : 'unread');
    });
  }
  if (sidebarShowAllButton) {
    sidebarShowAllButton.addEventListener('click', () => {
      changeSidebarFilter('all');
      if (sidebarUnreadFilterButton && typeof sidebarUnreadFilterButton.focus === 'function') {
        sidebarUnreadFilterButton.focus();
      }
    });
  }
  for (const menu of popoverMenus) {
    if (!menu) continue;
    menu.addEventListener('toggle', () => { if (menu.open) closePopoverMenus(menu); });
    menu.addEventListener('click', (event) => {
      const target = event.target;
      if (target && target.classList && target.classList.contains('menu-item')) menu.open = false;
    });
  }
  document.addEventListener('pointerdown', (event) => {
    readingMeter.interact(Date.now());
    const target = event.target;
    if (isLinkContextMenuOpen() && !(typeof linkContextMenu.contains === 'function' && linkContextMenu.contains(target))) {
      closeLinkContextMenu(false);
    }
    if (isArticleContextMenuOpen() && !(typeof articleContextMenu.contains === 'function' && articleContextMenu.contains(target))) {
      closeArticleContextMenu(false);
    }
    for (const menu of popoverMenus) {
      if (menu && menu.open && !(typeof menu.contains === 'function' && menu.contains(target))) menu.open = false;
    }
  });
  if (typeof window.addEventListener === 'function') {
    // Clicks inside the article frame never reach this document; the window blurs instead.
    window.addEventListener('blur', () => { closePopoverMenus(null); });
  }
  applySidebarCollapsed(getStoredSidebarCollapsed());

  document.addEventListener('keydown', (event) => {
    if (isArticleContextMenuOpen() && handleArticleContextMenuKeydown(event)) return;
    if (isLinkContextMenuOpen() && handleLinkContextMenuKeydown(event)) return;
    const keyTarget = event.target;
    if ((event.key === 'ContextMenu' || (event.key === 'F10' && event.shiftKey)) &&
        keyTarget?.classList?.contains('article-card') && typeof keyTarget.getAttribute === 'function') {
      // macOS browsers never turn these keys into a contextmenu event.
      openArticleContextMenu(keyTarget.getAttribute('data-item-id'), keyTarget, { preventDefault: () => event.preventDefault() });
      return;
    }
    if (event.key === 'Escape' && popoverMenus.some((menu) => menu && menu.open)) {
      closePopoverMenus(null);
      return;
    }
    handleArticleNavigationKeydown(event);
  });

  document.addEventListener('pointermove', (event) => {
    updateColumnResize(event);
  });

  document.addEventListener('pointerup', () => {
    endColumnResize();
  });

  document.addEventListener('pointercancel', () => {
    endColumnResize();
  });

  wireColumnResizer(sidebarColumnResizer, 'sidebar');
  wireColumnResizer(streamColumnResizer, 'stream');
  if (typeof window.addEventListener === 'function') {
    window.addEventListener('offline',()=>{if(offlineLibrary){offlineSession=true;inFlightMembershipRequests.clear();viewStates.clear();renderOfflineBanner();void loadSubscriptionsAndUnreadCounts({forceUnread:true});}});
    window.addEventListener('resize', () => {
      if (isReaderVisible()) {
        applyStoredColumnWidths();
      }
    });
    window.addEventListener('online', () => {
      void sharedReader?.sync();
      if(offlineLibrary)void syncOfflineLibrary(false);
      void revalidateActiveView({ reconnected: true });
    });
  }
  if (typeof document.addEventListener === 'function') {
    document.addEventListener('visibilitychange', () => {
      if (!document.visibilityState || document.visibilityState === 'visible') {
        void sharedReader?.sync();
        readingMeter.tick(Date.now(), false);
        // Coming back after 15 minutes is a new look at the list, not the same one (the iOS app uses the same interval).
        if (readingLogHiddenAt && Date.now() - readingLogHiddenAt >= 15 * 60 * 1000) impressionSession = null;
        readingLogHiddenAt = 0;
        void revalidateActiveView();
        scheduleForYouPoolRefresh();
      } else {
        void sharedReader?.sync();
        flushReadingLog();
        readingLogHiddenAt = Date.now();
        if (impressionSession) impressionSession.since = {};
      }
    });
  }
  if (typeof window.addEventListener === 'function') window.addEventListener('pagehide', flushReadingLog);
  if (typeof window.setInterval === 'function') window.setInterval(readingLogTick, 500);

  if (config.baseUrl) {
    document.documentElement.setAttribute('data-base-url', config.baseUrl);
  }

  applyTheme(getStoredTheme());
  applyLook(getStoredLook());
  applySidebarFilter(getStoredSidebarFilter());
  // Cards opens on Home.
  cardsHomeShown = isCardsLook();
  if (typeof window.matchMedia === 'function') {
    const systemThemeQuery = window.matchMedia('(prefers-color-scheme: dark)');
    if (systemThemeQuery && typeof systemThemeQuery.addEventListener === 'function') {
      systemThemeQuery.addEventListener('change', () => {
        if (hasStoredTheme()) {
          syncReaderFrameTheme();
          return;
        }
        applyTheme(getSystemTheme());
        renderArticles();
        renderReader();
      });
    }
  }
  // A browser that never chose marks stories read when opened, as the iOS app does.
  try { const storedAutoRead = window.localStorage.getItem(autoReadStorageKey);
    autoReadPolicy = storedAutoRead === null ? 'opened' : normalizeAutoReadPolicy(storedAutoRead); }
  catch (_error) { autoReadPolicy = 'opened'; }
  autoReadSelect.value = autoReadPolicy;
  try { showReadingTime = window.localStorage.getItem(showReadingTimeStorageKey) !== '0'; }
  catch (_error) { showReadingTime = true; }
  showReadingTimeCheckbox.checked = showReadingTime;
  savedFilters = readStoredSavedFilters();
  applyArticleListMode(getStoredArticleListMode());
  updateColumnResizerState();

  const existingToken = getStoredToken();
  if (!existingToken) setLoggedOut('');
  void (async () => {
    // A remembered browser trades its cookie for a fresh token on every load, even with a token
    // stored in the tab: that is what rolls the 30 days forward for a device in daily use.
    const attemptId = activeLoginAttemptId;
    if (await restoreRememberedSession() || attemptId !== activeLoginAttemptId || !existingToken) return;
    beginAuthenticatedSession(existingToken, getStoredAccountHash());
    const validationId = startValidation();
    validateToken(existingToken).then((isValid) => {
      if (!isActiveValidation(validationId)) {
        return;
      }

      if (isValid) {
        setLoggedIn();
        void restoreOrBootstrapReader();
      } else if (loginError.textContent === '') {
        setLoggedOut('');
      }
    }).catch(async () => {
      if (!isActiveValidation(validationId)) {
        return;
      }

      try {const library=await openOfflineLibrary(true);if(!isActiveValidation(validationId))return;
        if(library){offlineSession=true;setLoggedIn();await restoreOrBootstrapReader();return;}
      }catch(_){}
      if(isActiveValidation(validationId))setLoggedOut('Could not restore session.', true);
    });
  })();
})();
`.trim();
}

function renderBrowserAppThemeBootstrapScript(): string {
	return `
(() => {
  try {
    const storedTheme = window.localStorage.getItem(${JSON.stringify(THEME_STORAGE_KEY)});
    const systemDark = typeof window.matchMedia === 'function' && window.matchMedia('(prefers-color-scheme: dark)').matches;
    const theme = storedTheme === null ? (systemDark ? 'dark' : 'light') : storedTheme === 'dark' ? 'dark' : 'light';
    document.documentElement.setAttribute('data-theme', theme);
  } catch (_error) {
    document.documentElement.setAttribute('data-theme', 'light');
  }
})();
`.trim();
}


function escapeHtml(value: string): string {
	return value
		.replace(/&/g, '&amp;')
		.replace(/"/g, '&quot;')
		.replace(/</g, '&lt;')
		.replace(/>/g, '&gt;');
}

function escapeJsonScript(value: string): string {
	return value.replace(/</g, '\\u003c');
}

function escapeInlineScript(value: string): string {
	return value.replace(/<\/script/gi, '<\\/script').replace(/<!--/g, '<\\!--');
}
