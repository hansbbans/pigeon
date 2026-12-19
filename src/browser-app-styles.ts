import { ALLO_FONT_FACE, GEIST_SERIF_FONT_FACE } from './browser-fonts';

// Visual layer for the browser reader. Quiet, Reeder-style: three hairline-separated
// columns, icon-only toolbars, one muted accent, and a neutral graphite dark mode.

// Icons: Tabler Icons (https://tabler.io/icons), MIT License, Copyright (c) 2020-2026 Paweł Kuna.
// Outline glyphs share one stroke; 'F:' marks Tabler's filled variants.
const ICON_PATHS: Record<string, string> = {
	search: "<path d='M3 10a7 7 0 1 0 14 0a7 7 0 1 0 -14 0' /> <path d='M21 21l-6 -6' />",
	check: "<path d='M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0' /> <path d='M9 12l2 2l4 -4' />",
	"check-filled": "F:<path d='M17 3.34a10 10 0 1 1 -14.995 8.984l-.005 -.324l.005 -.324a10 10 0 0 1 14.995 -8.336zm-1.293 5.953a1 1 0 0 0 -1.32 -.083l-.094 .083l-3.293 3.292l-1.293 -1.292l-.094 -.083a1 1 0 0 0 -1.403 1.403l.083 .094l2 2l.094 .083a1 1 0 0 0 1.226 0l.094 -.083l4 -4l.083 -.094a1 1 0 0 0 -.083 -1.32z' />",
	tick: "<path d='M5 12l5 5l10 -10' />",
	"check-all": "<path d='M3.5 5.5l1.5 1.5l2.5 -2.5' /> <path d='M3.5 11.5l1.5 1.5l2.5 -2.5' /> <path d='M3.5 17.5l1.5 1.5l2.5 -2.5' /> <path d='M11 6l9 0' /> <path d='M11 12l9 0' /> <path d='M11 18l9 0' />",
	star: "<path d='M12 17.75l-6.172 3.245l1.179 -6.873l-5 -4.867l6.9 -1l3.086 -6.253l3.086 6.253l6.9 1l-5 4.867l1.179 6.873l-6.158 -3.245' />",
	"star-filled": "F:<path d='M8.243 7.34l-6.38 .925l-.113 .023a1 1 0 0 0 -.44 1.684l4.622 4.499l-1.09 6.355l-.013 .11a1 1 0 0 0 1.464 .944l5.706 -3l5.693 3l.1 .046a1 1 0 0 0 1.352 -1.1l-1.091 -6.355l4.624 -4.5l.078 -.085a1 1 0 0 0 -.633 -1.62l-6.38 -.926l-2.852 -5.78a1 1 0 0 0 -1.794 0l-2.853 5.78z' />",
	share: "<path d='M8 9h-1a2 2 0 0 0 -2 2v8a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-8a2 2 0 0 0 -2 -2h-1' /> <path d='M12 14v-11' /> <path d='M9 6l3 -3l3 3' />",
	open: "<path d='M12 6h-6a2 2 0 0 0 -2 2v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-6' /> <path d='M11 13l9 -9' /> <path d='M15 4h5v5' />",
	more: "<path d='M4 12a1 1 0 1 0 2 0a1 1 0 1 0 -2 0' /> <path d='M11 12a1 1 0 1 0 2 0a1 1 0 1 0 -2 0' /> <path d='M18 12a1 1 0 1 0 2 0a1 1 0 1 0 -2 0' />",
	undo: "<path d='M9 14l-4 -4l4 -4' /> <path d='M5 10h11a4 4 0 1 1 0 8h-1' />",
	sidebar: "<path d='M4 6a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2l0 -12' /> <path d='M9 4l0 16' />",
	back: "<path d='M15 6l-6 6l6 6' />",
	chevron: "<path d='M9 6l6 6l-6 6' />",
	gear: "<path d='M10.325 4.317c.426 -1.756 2.924 -1.756 3.35 0a1.724 1.724 0 0 0 2.573 1.066c1.543 -.94 3.31 .826 2.37 2.37a1.724 1.724 0 0 0 1.065 2.572c1.756 .426 1.756 2.924 0 3.35a1.724 1.724 0 0 0 -1.066 2.573c.94 1.543 -.826 3.31 -2.37 2.37a1.724 1.724 0 0 0 -2.572 1.065c-.426 1.756 -2.924 1.756 -3.35 0a1.724 1.724 0 0 0 -2.573 -1.066c-1.543 .94 -3.31 -.826 -2.37 -2.37a1.724 1.724 0 0 0 -1.065 -2.572c-1.756 -.426 -1.756 -2.924 0 -3.35a1.724 1.724 0 0 0 1.066 -2.573c-.94 -1.543 .826 -3.31 2.37 -2.37c1 .608 2.296 .07 2.572 -1.065' /> <path d='M9 12a3 3 0 1 0 6 0a3 3 0 0 0 -6 0' />",
	library: "<path d='M5 5a1 1 0 0 1 1 -1h2a1 1 0 0 1 1 1v14a1 1 0 0 1 -1 1h-2a1 1 0 0 1 -1 -1l0 -14' /> <path d='M9 5a1 1 0 0 1 1 -1h2a1 1 0 0 1 1 1v14a1 1 0 0 1 -1 1h-2a1 1 0 0 1 -1 -1l0 -14' /> <path d='M5 8h4' /> <path d='M9 16h4' /> <path d='M13.803 4.56l2.184 -.53c.562 -.135 1.133 .19 1.282 .732l3.695 13.418a1.02 1.02 0 0 1 -.634 1.219l-.133 .041l-2.184 .53c-.562 .135 -1.133 -.19 -1.282 -.732l-3.695 -13.418a1.02 1.02 0 0 1 .634 -1.219l.133 -.041' /> <path d='M14 9l4 -1' /> <path d='M16 16l3.923 -.98' />",
	moon: "<path d='M12 3c.132 0 .263 0 .393 0a7.5 7.5 0 0 0 7.92 12.446a9 9 0 1 1 -8.313 -12.454l0 .008' />",
	sun: "<path d='M8 12a4 4 0 1 0 8 0a4 4 0 1 0 -8 0' /> <path d='M3 12h1m8 -9v1m8 8h1m-9 8v1m-6.4 -15.4l.7 .7m12.1 -.7l-.7 .7m0 11.4l.7 .7m-12.1 -.7l-.7 .7' />",
	logout: "<path d='M14 8v-2a2 2 0 0 0 -2 -2h-7a2 2 0 0 0 -2 2v12a2 2 0 0 0 2 2h7a2 2 0 0 0 2 -2v-2' /> <path d='M9 12h12l-3 -3' /> <path d='M18 15l3 -3' />",
	close: "<path d='M18 6l-12 12' /> <path d='M6 6l12 12' />",
	inbox: "<path d='M4 6a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2l0 -12' /> <path d='M4 13h3l3 3h4l3 -3h3' />",
	unread: "<path d='M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0' />",
	today: "<path d='M4 7a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-12' /> <path d='M16 3v4' /> <path d='M8 3v4' /> <path d='M4 11h16' /> <path d='M11 15h1' /> <path d='M12 15v3' />",
	week: "<path d='M4 7a2 2 0 0 1 2 -2h12a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-12' /> <path d='M16 3v4' /> <path d='M8 3v4' /> <path d='M4 11h16' /> <path d='M7 14h.013' /> <path d='M10.01 14h.005' /> <path d='M13.01 14h.005' /> <path d='M16.015 14h.005' /> <path d='M7.01 17h.005' /> <path d='M10.01 17h.005' /> <path d='M13.015 17h.005' />",
	recent: "<path d='M3 12a9 9 0 1 0 18 0a9 9 0 0 0 -18 0' /> <path d='M12 7v5l3 3' />",
	sparkle: "<path d='M16 18a2 2 0 0 1 2 2a2 2 0 0 1 2 -2a2 2 0 0 1 -2 -2a2 2 0 0 1 -2 2m0 -12a2 2 0 0 1 2 2a2 2 0 0 1 2 -2a2 2 0 0 1 -2 -2a2 2 0 0 1 -2 2m-7 12a6 6 0 0 1 6 -6a6 6 0 0 1 -6 -6a6 6 0 0 1 -6 6a6 6 0 0 1 6 6' />",
	rss: "<path d='M4 19a1 1 0 1 0 2 0a1 1 0 1 0 -2 0' /> <path d='M4 4a16 16 0 0 1 16 16' /> <path d='M4 11a9 9 0 0 1 9 9' />",
	bookmark: "<path d='M18 7v14l-6 -4l-6 4v-14a4 4 0 0 1 4 -4h4a4 4 0 0 1 4 4z' />",
	archive: "<path d='M3 6a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2' /> <path d='M5 8v10a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-10' /> <path d='M10 12l4 0' />",
	"archive-filled": "F:<path d='M2 3m0 2a2 2 0 0 1 2 -2h16a2 2 0 0 1 2 2v0a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2z' /> <path d='M19 9c.513 0 .936 .386 .993 .883l.007 .117v8a3 3 0 0 1 -2.824 2.995l-.176 .005h-10a3 3 0 0 1 -2.995 -2.824l-.005 -.176v-8a1 1 0 0 1 .883 -.993l.117 -.007h14zm-5 2h-4l-.117 .007a1 1 0 0 0 0 1.986l.117 .007h4l.117 -.007a1 1 0 0 0 0 -1.986l-.117 -.007z' />",
	trash: "<path d='M4 7l16 0' /> <path d='M10 11l0 6' /> <path d='M14 11l0 6' /> <path d='M5 7l1 12a2 2 0 0 0 2 2h8a2 2 0 0 0 2 -2l1 -12' /> <path d='M9 7v-3a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v3' />",
	transcript: "<path d='M3 7a2 2 0 0 1 2 -2h14a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-10' /> <path d='M10 10.5a1.5 1.5 0 0 0 -3 0v3a1.5 1.5 0 0 0 3 0' /> <path d='M17 10.5a1.5 1.5 0 0 0 -3 0v3a1.5 1.5 0 0 0 3 0' />",
	cards: "<path d='M4 5a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4' /> <path d='M14 5a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4' /> <path d='M4 15a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4' /> <path d='M14 15a1 1 0 0 1 1 -1h4a1 1 0 0 1 1 1v4a1 1 0 0 1 -1 1h-4a1 1 0 0 1 -1 -1l0 -4' />",
	home: "<path d='M5 12l-2 0l9 -9l9 9l-2 0' /> <path d='M5 12v7a2 2 0 0 0 2 2h10a2 2 0 0 0 2 -2v-7' /> <path d='M9 21v-6a2 2 0 0 1 2 -2h2a2 2 0 0 1 2 2v6' />",
	link: "<path d='M9 15l6 -6' /> <path d='M11 6l.463 -.536a5 5 0 0 1 7.071 7.072l-.534 .464' /> <path d='M13 18l-.397 .534a5.068 5.068 0 0 1 -7.127 0a4.972 4.972 0 0 1 0 -7.071l.524 -.463' />",
	filter: "<path d='M4 4h16v2.172a2 2 0 0 1 -.586 1.414l-4.414 4.414v7l-6 2v-8.5l-4.48 -4.928a2 2 0 0 1 -.52 -1.345v-2.227' />",
	"filter-filled": "F:<path d='M20 3h-16a1 1 0 0 0 -1 1v2.227l.008 .223a3 3 0 0 0 .772 1.795l4.22 4.641v8.114a1 1 0 0 0 1.316 .949l6 -2l.108 -.043a1 1 0 0 0 .576 -.906v-6.586l4.121 -4.12a3 3 0 0 0 .879 -2.123v-2.171a1 1 0 0 0 -1 -1z' />",
};

const DATA_ICON_BUTTONS = [
	'search', 'check', 'check-all', 'star', 'share', 'open', 'more', 'undo',
	'sidebar', 'back', 'gear', 'library', 'logout', 'close', 'archive',
	'trash', 'link', 'transcript', 'cards', 'filter',
];

function iconUrl(name: string): string {
	const markup = ICON_PATHS[name];
	const filled = markup.startsWith('F:');
	const paint = filled ? "fill='black' stroke='none'" : "fill='none' stroke='black' stroke-width='1.75' stroke-linecap='round' stroke-linejoin='round'";
	const svg = `<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' ${paint}>${markup.replace(/^F:/, '').replace(/"/g, "'")}</svg>`;
	return `url("data:image/svg+xml,${encodeURIComponent(svg).replace(/'/g, '%27')}")`;
}

function iconVariables(): string {
	return Object.keys(ICON_PATHS)
		.map((name) => `        --icon-${name}: ${iconUrl(name)};`)
		.join('\n');
}

function dataIconRules(): string {
	return DATA_ICON_BUTTONS
		.map((name) => `      [data-icon="${name}"] { --icon: var(--icon-${name}); }`)
		.join('\n');
}

export function renderBrowserAppStyles(): string {
	return `
      ${GEIST_SERIF_FONT_FACE}
      ${ALLO_FONT_FACE}
      :root {
        color-scheme: light;
        --page: #ffffff;
        --sidebar: #f5f5f6;
        --list: #ffffff;
        --surface: #ffffff;
        --surface-raised: #ffffff;
        --hover: #f0f0f2;
        --selected: #ebebee;
        --sidebar-selected: #e3e3e7;
        --border: #e4e4e7;
        --hairline: #efeff1;
        --text: #1c1c1e;
        --text-secondary: #48484a;
        --muted: #6e6e73;
        --accent: #0063d1;
        --accent-soft: rgba(0, 99, 209, 0.10);
        --star: #e3a008;
        --danger: #c4382b;
        --frame: #ffffff;
        /* Cards look: white tiles on the grouped grey, bars and kickers from the iOS palette. */
        --grouped: #f2f2f7;
        --tile: #ffffff;
        --kicker-1: #b3261e;
        --kicker-2: #1f6f6a;
        --kicker-3: #3a5ba0;
        --kicker-4: #8a5a00;
        --kicker-5: #6a57c9;
        --kicker-6: #2e7d32;
        --kicker-7: #a2386b;
        --kicker-8: #5d4037;
        --scrim: rgba(0, 0, 0, 0.18);
        --shadow: 0 1px 2px rgba(0, 0, 0, 0.06), 0 12px 40px rgba(0, 0, 0, 0.12);
        --radius: 8px;
        --font: -apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', 'Helvetica Neue', sans-serif;
        /* The reading typeface (Settings → Reading → Typeface); the app sets it from the saved preference. */
        --reading-font: 'Geist Serif', 'New York', 'Iowan Old Style', Georgia, serif;
${iconVariables()}
      }

      html[data-theme="dark"] {
        color-scheme: dark;
        --page: #1f1f21;
        --sidebar: #19191b;
        --list: #1c1c1e;
        --surface: #1f1f21;
        --surface-raised: #2a2a2d;
        --hover: #262629;
        --selected: #2c2c2f;
        --sidebar-selected: #2e2e31;
        --border: #2e2e31;
        --hairline: #262628;
        --text: #e8e8ea;
        --text-secondary: #b4b4b9;
        --muted: #8e8e94;
        --accent: #409cff;
        --accent-soft: rgba(64, 156, 255, 0.18);
        --star: #f0b429;
        --danger: #ff8a7a;
        --frame: #1f1f21;
        --grouped: #141416;
        --tile: #1f1f21;
        --kicker-1: #ff8a80;
        --kicker-2: #6fd6cc;
        --kicker-3: #9db6ff;
        --kicker-4: #f2c14e;
        --kicker-5: #bcaeff;
        --kicker-6: #8bd48f;
        --kicker-7: #f59ac4;
        --kicker-8: #d7b8a8;
        --scrim: rgba(0, 0, 0, 0.45);
        --shadow: 0 1px 2px rgba(0, 0, 0, 0.4), 0 16px 48px rgba(0, 0, 0, 0.5);
      }

      * { box-sizing: border-box; }

      html { background: var(--page); }

      body {
        margin: 0;
        min-height: 100vh;
        font: 14px/1.45 var(--font);
        color: var(--text);
        background: var(--page);
        -webkit-font-smoothing: antialiased;
      }

      button, input, select, textarea { font: inherit; color: inherit; }

      a { color: var(--accent); }

      .hidden { display: none !important; }

      /* Plain controls: quiet outlines, no fills. */
      button {
        border: 1px solid var(--border);
        border-radius: 7px;
        background: transparent;
        color: var(--text);
        cursor: pointer;
        padding: 0.4rem 0.8rem;
        font-size: 0.875rem;
        line-height: 1.3;
        transition: background 120ms ease, color 120ms ease, border-color 120ms ease;
      }

      @media (hover: hover) { button:hover { background: var(--hover); } }

      button[disabled] { cursor: default; opacity: 0.45; }
      button[disabled]:hover { background: transparent; }

      button:focus-visible, summary:focus-visible, input:focus-visible, select:focus-visible, textarea:focus-visible {
        outline: 2px solid var(--accent);
        outline-offset: 1px;
      }

      button[type="submit"], .primary-button {
        background: var(--text);
        border-color: var(--text);
        color: var(--page);
      }

      button[type="submit"]:hover, .primary-button:hover {
        background: var(--text);
        opacity: 0.88;
      }

      input:not([type="checkbox"]):not([type="radio"]), select, textarea {
        width: 100%;
        padding: 0.45rem 0.65rem;
        border: 1px solid var(--border);
        border-radius: 7px;
        background: var(--surface);
        color: var(--text);
        font-size: 0.875rem;
      }

      select { width: auto; max-width: 100%; }

      input[type="checkbox"], input[type="radio"] { accent-color: var(--accent); }

      summary { cursor: pointer; list-style: none; }
      summary::-webkit-details-marker { display: none; }

      .sheet summary, .menu-panel summary, :is(.ed-page, .ed-inset) summary {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 0.4rem;
      }

      .sheet summary::after, .menu-panel summary::after, :is(.ed-page, .ed-inset) summary::after {
        content: "";
        width: 10px;
        height: 10px;
        flex: none;
        background: var(--muted);
        -webkit-mask: var(--icon-chevron) center / contain no-repeat;
        mask: var(--icon-chevron) center / contain no-repeat;
        transition: transform 160ms ease;
      }

      :is(.sheet, .menu-panel, .ed-page, .ed-context) details[open] > summary::after { transform: rotate(90deg); }

      /* Icon buttons: the label stays in the DOM for assistive tech, the glyph is a mask. */
      .icon-button {
        width: 2rem;
        height: 2rem;
        flex: none;
        display: inline-grid;
        place-items: center;
        padding: 0;
        border: 0;
        border-radius: 7px;
        background: transparent;
        color: var(--muted);
        font-size: 0;
        line-height: 0;
        list-style: none;
      }

      .icon-button::-webkit-details-marker { display: none; }

      .icon-button::before {
        content: "";
        width: 1.15rem;
        height: 1.15rem;
        background: currentColor;
        -webkit-mask: var(--icon) center / contain no-repeat;
        mask: var(--icon) center / contain no-repeat;
      }

      @media (hover: hover) { .icon-button:hover { background: var(--hover); color: var(--text); } }
      .icon-button[disabled]:hover { background: transparent; color: var(--muted); }
      .icon-button[aria-busy="true"] { animation: pigeon-pulse 900ms ease-in-out infinite alternate; }

      @keyframes pigeon-pulse { from { opacity: 1; } to { opacity: 0.35; } }

${dataIconRules()}
      [data-icon="theme"] { --icon: var(--icon-moon); }
      [data-icon="theme"][aria-pressed="true"] { --icon: var(--icon-sun); }

      #sidebar-unread-filter-button[aria-pressed="true"] { --icon: var(--icon-filter-filled); background: var(--sidebar-selected); color: var(--text); }
      #mark-unread-button[data-read="true"] { --icon: var(--icon-check-filled); color: var(--text-secondary); }
      #mark-unread-button[data-icon="archive"][data-read="true"] { --icon: var(--icon-archive-filled); }
      #star-article-button[aria-pressed="true"] { --icon: var(--icon-star-filled); color: var(--star); }

      /* Sign in */
      #app { min-height: 100vh; }

      .login-shell {
        min-height: 100vh;
        display: grid;
        place-items: center;
        padding: 2rem 1rem;
        background: var(--sidebar);
      }

      .login-card {
        width: min(22rem, 100%);
        padding: 2rem 1.75rem 1.5rem;
        border: 1px solid var(--border);
        border-radius: 14px;
        background: var(--surface);
        box-shadow: var(--shadow);
      }

      .login-card h1 { margin: 0 0 0.35rem; font-size: 1.35rem; font-weight: 650; letter-spacing: -0.01em; }
      .login-card > p { margin: 0; color: var(--text-secondary); }

      .login-server {
        display: flex;
        justify-content: space-between;
        gap: 0.75rem;
        margin-top: 1.25rem;
        color: var(--muted);
        font-size: 0.8rem;
      }

      .login-server strong { min-width: 0; overflow-wrap: anywhere; text-align: right; font-weight: 500; color: var(--text-secondary); }

      #login-form { display: grid; gap: 0.75rem; margin-top: 1rem; }
      .login-field { display: grid; gap: 0.35rem; }
      .login-field-label { font-size: 0.8rem; font-weight: 600; color: var(--text-secondary); }
      .login-remember { display: flex; align-items: center; gap: 0.5rem; font-size: 0.85rem; color: var(--text-secondary); }
      .login-remember input { margin: 0; }
      .login-help { margin: 0; color: var(--muted); font-size: 0.8rem; line-height: 1.45; }
      .login-help strong { font-weight: 600; color: var(--text-secondary); }
      #login-button { padding: 0.55rem; }
      #login-error { min-height: 1.1rem; color: var(--danger); font-size: 0.85rem; }

      .session-recovery { display: grid; gap: 0.5rem; margin-top: 0.5rem; padding-top: 1rem; border-top: 1px solid var(--hairline); }
      #clear-session-button { justify-self: start; border: 0; padding: 0; color: var(--muted); font-size: 0.8rem; text-decoration: underline; }
      #clear-session-button:hover { background: none; color: var(--text); }

      /* Reader shell: three columns that fill the window. */
      .reader-shell { height: 100dvh; }
      .reader-shell:focus { outline: none; }
      .reader-window { height: 100%; display: flex; flex-direction: column; }

      .reader-grid {
        --sidebar-column-width: 224px;
        --stream-column-width: 340px;
        flex: 1 1 auto;
        min-height: 0;
        display: grid;
        grid-template-columns:
          minmax(14rem, var(--sidebar-column-width))
          0
          minmax(18rem, var(--stream-column-width))
          0
          minmax(0, 1fr);
        grid-template-areas: "sidebar sidebar-resizer stream stream-resizer reader";
      }

      .reader-grid.is-sidebar-collapsed {
        grid-template-columns: 0 0 minmax(18rem, var(--stream-column-width)) 0 minmax(0, 1fr);
      }

      .reader-grid.is-sidebar-collapsed #feeds-panel,
      .reader-grid.is-sidebar-collapsed #sidebar-column-resizer { visibility: hidden; }

      .panel { min-width: 0; min-height: 0; display: flex; flex-direction: column; }

      #feeds-panel { grid-area: sidebar; background: var(--sidebar); border-right: 1px solid var(--border); overflow: hidden; }
      #articles-panel { grid-area: stream; background: var(--list); border-right: 1px solid var(--border); }
      #reader-panel { grid-area: reader; background: var(--page); }

      .column-resizer {
        position: relative;
        z-index: 3;
        width: 0;
        padding: 0;
        border: 0;
        border-radius: 0;
        background: none;
        cursor: col-resize;
        touch-action: none;
      }

      .column-resizer::before {
        content: "";
        position: absolute;
        top: 0;
        bottom: 0;
        left: -4px;
        width: 8px;
      }

      .column-resizer:hover, .column-resizer.is-dragging { background: none; }
      .column-resizer:hover::before, .column-resizer.is-dragging::before { background: linear-gradient(90deg, transparent 3px, var(--accent) 3px, var(--accent) 5px, transparent 5px); }
      .column-resizer:focus-visible { outline: 2px solid var(--accent); outline-offset: 0; }
      .column-resizer[data-resizer="sidebar"] { grid-area: sidebar-resizer; }
      .column-resizer[data-resizer="stream"] { grid-area: stream-resizer; }

      .list-reset { margin: 0; padding: 0; list-style: none; }

      /* Sidebar */
      .sidebar-top {
        flex: none;
        height: 3.5rem;
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 0.5rem;
        padding: 0 0.75rem 0 1.1rem;
      }

      .sidebar-brand { margin: 0; font-size: 0.95rem; font-weight: 650; letter-spacing: -0.005em; }

      .sidebar-scroll { flex: 1 1 auto; min-height: 0; overflow: auto; padding: 0 0.5rem 1rem; }

      .sidebar-current { display: none; }

      .sidebar-section + .sidebar-section { margin-top: 0.9rem; }

      .pane-header { padding: 0 0.6rem 0.25rem; }

      .pane-header h2 {
        margin: 0;
        color: var(--muted);
        font-size: 0.75rem;
        font-weight: 600;
      }

      .pane-header .status-meta { display: none; }

      #real-views-section .pane-header { display: none; }

      .sidebar-section:has(> .list-shell > .list-reset:empty) { display: none; }

      .list-button {
        width: 100%;
        display: block;
        margin: 1px 0;
        padding: 0.32rem 0.6rem;
        border: 0;
        border-radius: 6px;
        background: transparent;
        color: var(--text);
        text-align: left;
        font-size: 0.85rem;
      }

      @media (hover: hover) { .list-button:hover { background: var(--hover); } }
      .list-button.is-active, .list-button.is-active:hover { background: var(--sidebar-selected); }
      .list-button.is-child { padding-left: 1.85rem; }

      .feed-row { display: flex; align-items: center; justify-content: space-between; gap: 0.5rem; }
      .feed-title-line { display: flex; align-items: center; gap: 0.55rem; min-width: 0; }

      .feed-title {
        min-width: 0;
        overflow: hidden;
        white-space: nowrap;
        text-overflow: ellipsis;
        font-weight: 400;
      }

      .list-button.is-active .feed-title { font-weight: 500; }

      .feed-icon { width: 16px; height: 16px; flex: none; border-radius: 4px; object-fit: cover; }

      .list-button[data-view-kind] .feed-title-line::before {
        content: "";
        width: 16px;
        height: 16px;
        flex: none;
        background: var(--text-secondary);
        -webkit-mask: var(--icon) center / contain no-repeat;
        mask: var(--icon) center / contain no-repeat;
      }

      .list-button[data-view-kind="feed"] .feed-title-line::before,
      .list-button[data-view-kind="folder"] .feed-title-line::before { display: none; }

      .list-button[data-view-kind="feed"] .feed-title-line:not(:has(.feed-icon))::before {
        display: block;
        background: var(--muted);
        -webkit-mask: var(--icon-rss) center / 14px no-repeat;
        mask: var(--icon-rss) center / 14px no-repeat;
      }

      .list-button[data-view-kind="all"] { --icon: var(--icon-inbox); }
      .list-button[data-view-kind="unread"] { --icon: var(--icon-unread); }
      .list-button[data-view-kind="today"] { --icon: var(--icon-today); }
      .list-button[data-view-kind="last-7-days"] { --icon: var(--icon-week); }
      .list-button[data-view-kind="recent"] { --icon: var(--icon-recent); }
      .list-button[data-view-kind="starred"] { --icon: var(--icon-star); }
      .list-button[data-view-kind="saved"] { --icon: var(--icon-bookmark); }
      .list-button[data-view-kind="recommended"] { --icon: var(--icon-sparkle); }
      .list-button[data-view-kind="home"] { --icon: var(--icon-home); }

      .feed-count {
        flex: none;
        color: var(--muted);
        font-size: 0.75rem;
        font-variant-numeric: tabular-nums;
      }

      .feed-meta { display: none; }

      .folder-list-item { position: relative; }
      .folder-list-item > .list-button { padding-left: calc(0.6rem + 16px + 0.55rem); }

      .folder-toggle {
        position: absolute;
        z-index: 1;
        top: 50%;
        left: calc(0.6rem - 4px);
        width: 24px;
        height: 24px;
        transform: translateY(-50%);
        display: grid;
        place-items: center;
        padding: 0;
        border: 0;
        border-radius: 5px;
        background: transparent;
        color: var(--muted);
      }

      .folder-toggle:hover { background: var(--hover); color: var(--text); }

      .feed-disclosure {
        width: 10px;
        height: 10px;
        background: currentColor;
        -webkit-mask: var(--icon-chevron) center / contain no-repeat;
        mask: var(--icon-chevron) center / contain no-repeat;
        transition: transform 160ms ease;
      }

      .folder-toggle[aria-expanded="true"] .feed-disclosure { transform: rotate(90deg); }

      @media (prefers-reduced-motion: reduce) { .feed-disclosure { transition: none; } }

      .sidebar-empty {
        margin-top: 0.9rem;
        padding: 0.25rem 0.6rem;
        color: var(--muted);
        font-size: 0.8rem;
      }

      .sidebar-empty p { margin: 0 0 0.25rem; }

      .sidebar-empty-action {
        padding: 0;
        border: 0;
        background: transparent;
        color: var(--accent);
        font-size: 0.8rem;
      }

      .sidebar-empty-action:hover { background: transparent; text-decoration: underline; }

      .sidebar-footer {
        display: flex;
        gap: 0.15rem;
        padding: 0.45rem 0.6rem;
        border-top: 1px solid var(--border);
      }

      .sidebar-footer #logout-button { margin-left: auto; }
      .sidebar-footer #logout-button:hover { color: var(--danger); }

      /* Article list */
      .stream-header { flex: none; padding: 0 0.6rem 0 1.4rem; }

      .stream-title-row { display: flex; align-items: center; gap: 0.25rem; height: 3.5rem; }
      .stream-title-row .sidebar-current { display: flex; align-items: baseline; gap: 0.5rem; flex: 1 1 auto; min-width: 0; }

      #articles-heading {
        display: block;
        flex: 0 1 auto;
        min-width: 0;
        overflow: hidden;
        white-space: nowrap;
        text-overflow: ellipsis;
        line-height: 1.25;
        font-size: 1.1rem;
        font-weight: 700;
        letter-spacing: -0.01em;
      }

      #articles-status { flex: 0 1 auto; min-width: 0; margin: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; color: var(--muted); font-size: 0.75rem; line-height: 1.3; font-variant-numeric: tabular-nums; }

      #stream-back-button { display: none; margin: 0 0.25rem 0 -0.75rem; }

      .article-query-controls { display: grid; gap: 0.45rem; }
      .article-query-controls:not(.is-searching) .article-query-search { display: none; }

      .article-query-search { display: flex; gap: 0.25rem; align-items: center; margin-bottom: 0.6rem; padding-right: 0.5rem; }
      .article-query-search input { flex: 1 1 auto; min-width: 0; padding: 0.35rem 0.6rem; border-radius: 7px; background: var(--hover); border-color: transparent; }
      .article-query-search .search-submit { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); }

      #article-query-status:empty, #offline-mode-banner:empty { display: none; }
      #article-query-status { margin: 0; color: var(--muted); font-size: 0.75rem; }

      .active-filter-bar {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 0.5rem;
        margin: 0 0.5rem 0.45rem 0;
        padding: 0.3rem 0.55rem;
        border-radius: 7px;
        background: var(--accent-soft);
        color: var(--text);
        font-size: 0.78rem;
        line-height: 1.3;
      }
      .text-action-button {
        border: 0;
        padding: 0.1rem 0.25rem;
        border-radius: 4px;
        background: transparent;
        color: var(--accent);
        font-size: 0.78rem;
        font-weight: 500;
        cursor: pointer;
      }
      .text-action-button:hover { text-decoration: underline; }
      #article-options-menu > summary[data-active="true"] {
        background: var(--accent-soft);
        color: var(--accent);
      }

      #offline-mode-banner {
        margin: 0.45rem 0.5rem 0 0;
        padding: 0.4rem 0.6rem;
        border-radius: 7px;
        background: var(--hover);
        color: var(--text-secondary);
        font-size: 0.78rem;
      }

      /* Pop-over menus built on <details>. */
      .menu { position: relative; }

      #article-actions-menu .menu-panel { max-height: 65dvh; overflow-y: auto; }
      .menu-panel {
        position: absolute;
        z-index: 30;
        top: calc(100% + 4px);
        right: 0;
        min-width: 15rem;
        max-width: calc(100vw - 1rem);
        display: grid;
        gap: 1px;
        padding: 0.35rem;
        border: 1px solid var(--border);
        border-radius: 10px;
        background: var(--surface-raised);
        box-shadow: var(--shadow);
        font-size: 0.85rem;
      }

      .context-menu { position: fixed; top: 0; left: 0; right: auto; z-index: 40; min-width: 12rem; }
      .menu-panel > label, .menu-bulk > label { white-space: nowrap; }

      .menu-panel > label, .menu-bulk > label, .menu-row {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 0.75rem;
        padding: 0.3rem 0.55rem;
        color: var(--text);
      }

      .menu-panel select { width: 9.5rem; padding: 0.25rem 0.45rem; }

      .menu-panel hr { width: 100%; margin: 0.3rem 0; border: 0; border-top: 1px solid var(--hairline); }

      .menu-panel .menu-heading { margin: 0.2rem 0.55rem 0; color: var(--muted); font-size: 0.75rem; font-weight: 600; }

      .menu-item {
        display: flex;
        align-items: center;
        gap: 0.5rem;
        width: 100%;
        padding: 0.4rem 0.55rem;
        border: 0;
        border-radius: 6px;
        background: transparent;
        color: var(--text);
        font-size: 0.85rem;
        text-align: left;
      }

      .menu-item:hover { background: var(--accent-soft); }
      .menu-item[disabled]:hover { background: transparent; }

      .menu-item[aria-pressed]::after {
        content: "";
        width: 14px;
        height: 14px;
        margin-left: auto;
        background: var(--accent);
        -webkit-mask: var(--icon-tick) center / contain no-repeat;
        mask: var(--icon-tick) center / contain no-repeat;
        visibility: hidden;
      }

      .menu-item[aria-pressed="true"]::after { visibility: visible; }

      .menu-panel details { padding: 0 0.55rem; }
      .menu-panel details > summary { padding: 0.4rem 0; }
      .menu-panel details[open] { padding-bottom: 0.5rem; }
      .menu-panel details label { display: grid; gap: 0.3rem; color: var(--text-secondary); font-size: 0.78rem; }
      .menu-panel details button { margin-top: 0.45rem; }

      .menu-bulk { display: grid; justify-items: end; gap: 0.5rem; padding: 0 0 0.35rem; }
      .menu-bulk > label { justify-self: stretch; }
      .menu-bulk button { margin-right: 0.55rem; }

      #article-page-controls { flex: none; display: flex; justify-content: space-between; padding: 0.25rem 0.75rem; border-bottom: 1px solid var(--hairline); }
      #article-page-controls button { border: 0; color: var(--accent); font-size: 0.8rem; padding: 0.25rem 0.4rem; }

      .list-shell { flex: 1 1 auto; min-height: 0; overflow: auto; }

      #articles-list-shell { border-top: 1px solid var(--hairline); }
      #load-more-button { display: block; margin: 0.75rem auto 1.25rem; border: 0; color: var(--accent); }
      .list-shell #load-more-button { margin-top: 0.25rem; }

      #articles-list { padding: 0.35rem 0.4rem 0.5rem; }

      #articles-list > li { position: relative; }

      #articles-list > li + li::before {
        content: "";
        position: absolute;
        top: 0;
        right: 0.7rem;
        left: 1rem;
        border-top: 1px solid var(--hairline);
      }

      #articles-list > li:has(> .is-active)::before,
      #articles-list > li:has(> .is-active) + li::before { visibility: hidden; }

      @media (hover: hover) {
        #articles-list > li:hover::before,
        #articles-list > li:hover + li::before { visibility: hidden; }
      }

      /* Folder sections: a quiet label above Today, Last 7 Days, each feed and the older feeds. */
      #articles-list > li.article-feed-header {
        display: flex;
        align-items: center;
        gap: 0.45rem;
        padding: 1.1rem 0.7rem 0.35rem 1rem;
        color: var(--muted);
        font-size: 0.7rem;
        font-weight: 600;
        letter-spacing: 0.06em;
        text-transform: uppercase;
      }
      #articles-list > li.article-feed-header:first-child { padding-top: 0.45rem; }
      #articles-list > li.article-feed-header + li::before { visibility: hidden; }
      .article-feed-header .feed-icon { width: 14px; height: 14px; border-radius: 3px; }
      .article-feed-header-title { min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
      /* Today and Last 7 Days lead the folder, so they read a step stronger than the feed labels. */
      #articles-list > li.article-feed-header.is-today,
      #articles-list > li.article-feed-header.is-last-7-days { color: var(--text-secondary); }
      #articles-list > li.article-feed-header.is-older-header { padding-top: 1.6rem; }
      .article-feed-header-button {
        display: flex;
        align-items: center;
        gap: 0.45rem;
        min-width: 0;
        max-width: 100%;
        margin: -0.2rem -0.3rem;
        padding: 0.2rem 0.3rem;
        border: 0;
        border-radius: 6px;
        background: transparent;
        color: inherit;
        font: inherit;
        letter-spacing: inherit;
        text-transform: inherit;
        cursor: pointer;
      }
      .article-feed-header-button:hover { color: var(--text); }
      .article-feed-header-button:focus-visible { outline: 2px solid var(--accent); outline-offset: 1px; }
      /* "N more": the rest of a section's loaded stories, right under them. */
      #articles-list > li.article-section-more::before { visibility: hidden; }
      .article-more-button {
        display: block;
        padding: 0.15rem 0.7rem 0.55rem 1rem;
        border: 0;
        background: transparent;
        color: var(--accent);
        font-size: 0.8rem;
        cursor: pointer;
      }
      .article-more-button:hover { text-decoration: underline; }
      .article-more-button:focus-visible { outline: 2px solid var(--accent); outline-offset: -2px; border-radius: 6px; }

      .article-card {
        position: relative;
        width: 100%;
        display: block;
        padding: 0.7rem 0.7rem 0.75rem 1rem;
        border: 0;
        border-radius: 8px;
        background: transparent;
        color: var(--text);
        text-align: left;
        font-size: inherit;
      }

      @media (hover: hover) { .article-card:hover { background: var(--hover); } }
      .article-card.is-active, .article-card.is-active:hover { background: var(--selected); }

      .article-card-grid { display: flex; gap: 0.75rem; align-items: flex-start; }
      .article-card-copy { flex: 1 1 auto; min-width: 0; display: flex; flex-direction: column; gap: 0.2rem; }

      .article-meta {
        order: -1;
        display: flex;
        gap: 0.5rem;
        color: var(--muted);
        font-size: 0.72rem;
        line-height: 1.3;
      }

      .article-source { min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
      .article-time { flex: none; margin-left: auto; font-variant-numeric: tabular-nums; }
      .article-length { flex: none; margin-left: auto; }
      .article-length + .article-time { margin-left: 0; }
      .article-length + .article-time::before { content: '·'; margin-right: 0.5rem; }

      .article-title { position: relative; display: block; font-size: 0.92rem; font-weight: 600; line-height: 1.3; letter-spacing: -0.003em; }

      .article-preview {
        display: -webkit-box;
        overflow: hidden;
        -webkit-line-clamp: 2;
        -webkit-box-orient: vertical;
        color: var(--text-secondary);
        font-size: 0.8rem;
        line-height: 1.4;
      }

      .article-card.saved-card.is-read:not(.is-active) .article-title { color: var(--text-secondary); font-weight: 500; }
      .article-card.is-read:not(.is-active) .article-preview { color: var(--muted); }
      /* Article rows. A read row the list already showed in full stays full,
         title and preview muted at the same weight, so it never rewraps or
         changes height. Other read rows are compact (is-compact, set by
         renderArticles, never on the open row): source and time over a
         one-line title, no preview or image. Unread rows stand out by shape. */
      .article-card.is-read:not(.is-active):not(.saved-card) .article-title { color: var(--muted); }
      .article-card.is-compact { padding-top: 0.45rem; padding-bottom: 0.5rem; }
      .article-card.is-compact .article-title { display: flex; align-items: baseline; font-weight: 400; }
      .article-card.is-compact .article-title-text { min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
      .article-card.is-compact .article-paywall { flex: none; }

      .article-star {
        position: absolute;
        top: 0.3em;
        left: -0.8rem;
        display: block;
        width: 0.6rem;
        height: 0.6rem;
        overflow: hidden;
        background: var(--star);
        color: transparent;
        -webkit-mask: var(--icon-star-filled) center / contain no-repeat;
        mask: var(--icon-star-filled) center / contain no-repeat;
      }

      .article-paywall {
        display: inline-block;
        margin-left: 0.4rem;
        padding: 0 0.35rem;
        border: 1px solid var(--border);
        border-radius: 4px;
        color: var(--muted);
        font-size: 0.65rem;
        font-weight: 500;
        letter-spacing: 0.02em;
        vertical-align: 0.12em;
      }

      .article-hero {
        width: 4rem;
        height: 4rem;
        flex: none;
        margin-top: 0.15rem;
        border-radius: 6px;
        background: var(--hover);
        object-fit: cover;
      }

      .article-card.is-read:not(.is-active) .article-hero { opacity: 0.6; }

      /* Read It Later: an editorial list, thumbnail first, no preview text. */
      .saved-filters {
        display: flex;
        flex-wrap: wrap;
        align-items: center;
        gap: 0.4rem;
        padding: 0 0.75rem 0.6rem;
      }
      .saved-filters select { width: auto; padding: 0.2rem 0.45rem; font-size: 0.78rem; color: var(--text-secondary); }
      .segmented { display: inline-flex; padding: 2px; border-radius: 7px; background: var(--hover); }
      .segmented button {
        padding: 0.18rem 0.6rem;
        border: 0;
        border-radius: 5px;
        background: transparent;
        color: var(--muted);
        font-size: 0.78rem;
      }
      .segmented button[aria-pressed="true"] { background: var(--surface-raised); color: var(--text); box-shadow: 0 1px 2px rgba(0, 0, 0, 0.08); }
      .saved-card-grid { display: flex; gap: 0.8rem; align-items: center; }
      .saved-thumbnail {
        width: 4.75rem;
        height: 3.2rem;
        flex: none;
        border-radius: 5px;
        background: var(--hover);
        object-fit: cover;
      }
      .saved-card-copy { flex: 1 1 auto; min-width: 0; display: flex; flex-direction: column; gap: 0.3rem; }
      .saved-title {
        display: -webkit-box;
        overflow: hidden;
        -webkit-line-clamp: 3;
        -webkit-box-orient: vertical;
        font-family: var(--reading-font);
        font-size: 1rem;
        font-weight: 600;
        line-height: 1.28;
        letter-spacing: 0;
      }
      .saved-meta { display: flex; gap: 0.45rem; min-width: 0; color: var(--muted); font-size: 0.72rem; line-height: 1.35; white-space: nowrap; }
      .saved-meta > span { flex: none; }
      .saved-meta > .article-source { flex: 0 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
      .saved-meta > span + span::before { content: '·'; margin-right: 0.45rem; }
      .saved-meta .article-length, .saved-meta .article-time { margin-left: 0; }
      .saved-state { color: var(--text-secondary); }
      .article-card.saved-card.is-read:not(.is-active) .saved-thumbnail { opacity: 0.6; }
      .saved-extraction {
        display: grid;
        gap: 0.6rem;
        margin: 0.4rem 0 0.2rem;
        padding: 0.8rem 0.9rem;
        border: 1px solid var(--hairline);
        border-radius: var(--radius);
        color: var(--text-secondary);
      }
      .saved-extraction p { margin: 0; }
      .saved-extraction-actions { display: flex; gap: 0.5rem; }
      .toast {
        position: fixed;
        left: 50%;
        bottom: 1.5rem;
        z-index: 60;
        transform: translateX(-50%);
        max-width: calc(100vw - 2rem);
        padding: 0.55rem 0.95rem;
        border-radius: 9px;
        background: var(--text);
        color: var(--page);
        box-shadow: var(--shadow);
        font-size: 0.85rem;
        pointer-events: none;
      }
      .toast[data-tone="error"] { background: var(--danger); color: #fff; }

      /* Editorial views share the stream and use its width, including a resized column. */
      .list-button[data-view-kind="edition"] { --icon: var(--icon-library); }
      .list-button[data-view-kind="best-links"] { --icon: var(--icon-link); }
      .list-button[data-view-kind="stories"] { --icon: var(--icon-transcript); }
      [data-editorial="true"] :is(#search-button, #article-options-menu, #article-query-form, #article-active-filters, #articles-status) { display: none; }
      #articles-list.is-editorial { container-type: inline-size; padding: 0 1rem 3rem; }
      .ed-page, .ed-inset { overflow-wrap: anywhere; line-height: 1.5; }
      .ed-page { padding-top: 0.85rem; }
      .ed-page p, .ed-inset p { margin: 0.4rem 0; }
      .ed-page h2, .ed-headline {
        display: block; margin: 0.3rem 0; padding: 0; border: none;
        font: 400 1.28rem/1.25 var(--reading-font); color: var(--text); text-decoration: none;
        text-align: left; overflow-wrap: anywhere; width: 100%;
      }
      .ed-page h2, .ed-lead .ed-headline { font-size: clamp(1.65rem, 6cqi, 2.25rem); line-height: 1.16; }
      .ed-headline:hover { text-decoration: underline; text-decoration-thickness: 1px; text-underline-offset: 0.14em; background: transparent; }
      .ed-headline.is-active { background: var(--hover); }
      .ed-page .ed-masthead + .ed-actions { justify-content: center; }
      @container (max-width: 26rem) {
        .ed-masthead + .ed-actions .segmented { width: 100%; }
        .ed-masthead + .ed-actions button { flex: 1; }
      }
      .ed-masthead { text-align: center; border-block: 2px solid var(--text); border-bottom-width: 1px; padding: 0.85rem 0; }
      .ed-masthead h2 { text-align: center; font-style: italic; }
      .ed-masthead progress { width: 60%; height: 0.4rem; accent-color: var(--accent); }
      .ed-page .ed-banner { padding: 0.6rem; background: var(--hover); font: 400 1.3rem var(--reading-font); text-align: center; }
      .ed-page h3 { margin: 1.6rem 0 0.25rem; font-size: 1rem; }
      .ed-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 16rem), 1fr)); column-gap: 1.5rem; }
      .ed-piece { min-width: 0; border-top: 1px solid var(--border); padding: 1rem 0; }
      .ed-discovery .ed-piece { padding: 1rem; background: var(--hover); border: none; border-radius: 12px; }
      .ed-kicker { text-transform: uppercase; letter-spacing: 0.08em; font-size: 0.7rem; font-weight: 700; color: var(--text-secondary); }
      .ed-meta, .ed-chip, .ed-badge { font: 500 0.8rem/1.45 var(--font); color: var(--text-secondary); }
      .ed-chip { border: 1px solid var(--border); padding: 0.15rem 0.55rem; border-radius: 999px; }
      .ed-badge { display: block; margin-top: 0.3rem; font-weight: 600; }
      .ed-actions { display: flex; flex-wrap: wrap; gap: 0.4rem; margin: 0.6rem 0; align-items: center; }
      .ed-page .segmented button { color: var(--text-secondary); min-width: 3.8rem; }
      .ed-page .segmented button[aria-pressed="true"] { font-weight: 700; color: var(--text); box-shadow: none; }
      :is(.ed-inset, .ed-page) :is(button, a, select, input, summary) { min-height: 44px; max-width: 100%; }
      :is(.ed-inset, .ed-page) button[disabled] { opacity: 1; color: var(--text-secondary); }
      .ed-timeline { list-style: none; padding-left: 1rem; border-left: 2px solid var(--border); }
      .ed-credit { display: inline-flex; align-items: center; padding: 0 0.45rem; border: 1px solid var(--border);
        border-radius: 12px; color: var(--text); font-size: 0.8rem; overflow-wrap: anywhere; text-align: left; text-decoration: underline; }
      .ed-page blockquote { padding-left: 1rem; margin: 0.75rem 0; border-left: 2px solid var(--border); }
      .ed-page blockquote p { font: 400 1rem/1.5 var(--reading-font); }
      :is(.ed-page, .ed-inset) summary { cursor: pointer; font-weight: 600; padding: 0.7rem 0; }
      .ed-inset { background: var(--sidebar); color: var(--text); border-radius: 12px; margin: 1rem 0; padding: 0.5rem 1rem; }
      .ed-inset h3 { margin: 0.5rem 0; }
      .ed-inset ul { padding-left: 1.25rem; }
      .ed-inset li + li { margin-top: 1rem; }
      .ed-inset li p { white-space: pre-wrap; font-size: 1rem; }
      .ed-follow label { display: grid; gap: 0.25rem; margin: 0.5rem 0; }
      .ed-follow :is(input, select) { width: 100%; min-width: 0; font-size: 1rem; }
      .ed-follow button[type="submit"][disabled] { color: var(--page); }
      [data-reading-theme="sepia"] .ed-context {
        --text: #433a2c; --text-secondary: #62533d; --sidebar: #f6ecd1; --border: #b9a57c; --hover: #ede2c9;
      }

      /* Reader */
      .reader-pane-surface {
        position: relative;
        height: 100%;
        min-height: 0;
        display: flex;
        flex-direction: column;
        width: 100%;
      }

      #reader-pane-toolbar {
        flex: none;
        height: 3.5rem;
        display: flex;
        align-items: center;
        gap: 0.15rem;
        padding: 0 0.75rem;
      }

      #reader-back-button { display: none; margin-right: auto; }

      #reader-action-status {
        flex: 1 1 auto;
        min-width: 0;
        margin: 0 0.5rem;
        overflow: hidden;
        white-space: nowrap;
        text-overflow: ellipsis;
        color: var(--muted);
        font-size: 0.78rem;
        text-align: right;
      }

      .reader-pane-actions { display: flex; align-items: center; gap: 0.15rem; }

      #reader-mode-select { min-width: 8rem; }

      .reader-scroll { flex: 1 1 auto; min-height: 0; overflow: auto; display: flex; flex-direction: column; }

      .reader-copy {
        width: 100%;
        max-width: calc(var(--reader-measure, 640px));
        margin: 0 auto;
        padding: 1.5rem var(--reader-gutter, 24px) 0;
      }

      .reader-kicker { display: flex; flex-wrap: wrap; align-items: baseline; gap: 0.4rem; margin: 0 0 0.6rem; color: var(--muted); font-size: 0.78rem; }
      .reader-kicker p { margin: 0; }
      #reader-source-label { color: var(--text-secondary); font-weight: 600; }
      #reader-source-note::before { content: "·"; margin-right: 0.4rem; }
      #reader-source-note:empty { display: none; }

      #articles-heading:focus, #reader-title:focus { outline: none; }

      #reader-title {
        display: block;
        font-family: var(--reading-font);
        font-size: clamp(1.5rem, 2.3vw, 2rem);
        font-weight: 700;
        line-height: 1.18;
        letter-spacing: -0.015em;
      }

      #reader-meta { margin: 0.6rem 0 0; color: var(--muted); font-size: 0.85rem; }
      #reader-meta:empty, #reader-reading-status:empty { display: none; }
      #reader-reading-status { margin: 0.3rem 0 0; color: var(--muted); font-size: 0.78rem; }

      #load-images-button { margin-top: 0.75rem; }

      .reader-copy.is-empty { margin: auto; padding: 0; text-align: center; }
      .reader-copy.is-empty .reader-kicker { display: none; }
      .reader-copy.is-empty #reader-title { color: var(--muted); font-family: var(--font); font-size: 0.95rem; font-weight: 500; letter-spacing: 0; }
      .reader-copy.is-empty #reader-meta { display: none; }
      .reader-scroll.is-empty .reader-frame-shell { display: none; }

      .reader-player-shell { width: 100%; max-width: var(--reader-measure, 640px); margin: 1.25rem auto 0; padding: 0 var(--reader-gutter, 24px); }
      .reader-player-label { display: none; }
      .reader-player-container { width: 100%; aspect-ratio: 16 / 9; min-height: 200px; overflow: hidden; border-radius: 10px; background: #000; }
      .reader-player-frame { display: block; width: 100%; height: 100%; min-height: 200px; border: 0; }
      .reader-player-bar { display: flex; align-items: center; justify-content: space-between; gap: 0.75rem; margin-top: 0.4rem; }
      .reader-player-fallback { display: inline-block; font-size: 0.8rem; }
      .transcript-button { display: inline-flex; align-items: center; gap: 0.35rem; padding: 0.25rem 0.6rem 0.25rem 0.45rem; border: 1px solid var(--border); border-radius: 999px; background: transparent; color: var(--text-secondary); font-size: 0.78rem; line-height: 1.2; cursor: pointer; }
      .transcript-button[hidden] { display: none; }
      .transcript-button::before { content: ""; width: 1rem; height: 1rem; background: currentColor; -webkit-mask: var(--icon) center / contain no-repeat; mask: var(--icon) center / contain no-repeat; }
      @media (hover: hover) { .transcript-button:hover { background: var(--hover); color: var(--text); } }
      .transcript-button[disabled] { cursor: default; }
      .transcript-button[aria-busy="true"] { animation: pigeon-pulse 900ms ease-in-out infinite alternate; }
      .transcript-status { margin: 0.35rem 0 0; color: var(--muted); font-size: 0.78rem; }
      .transcript-status:empty { display: none; }
      .reader-transcript { position: relative; max-height: min(22rem, 45vh); margin-top: 0.75rem; padding: 0.25rem 0; overflow-y: auto; overscroll-behavior: contain; border-top: 1px solid var(--hairline); border-bottom: 1px solid var(--hairline); }
      .reader-transcript:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
      .transcript-chapter { display: flex; align-items: baseline; gap: 0.6rem; margin: 0.9rem 0 0.2rem; padding: 0 0.5rem; color: var(--text); font-size: 0.72rem; font-weight: 600; letter-spacing: 0.04em; text-transform: uppercase; cursor: pointer; }
      .transcript-chapter:first-child { margin-top: 0.35rem; }
      .transcript-segment { display: grid; grid-template-columns: 3.6rem 1fr; gap: 0.35rem; margin: 0; padding: 0.35rem 0.5rem; border-radius: 6px; color: var(--text-secondary); font-family: var(--reading-font); font-size: 0.93rem; line-height: 1.5; cursor: pointer; transition: background 120ms ease, color 120ms ease; }
      @media (hover: hover) { .transcript-segment:hover { background: var(--hover); } }
      .transcript-segment.is-active { background: var(--accent-soft); color: var(--text); }
      .transcript-time { justify-self: start; align-self: start; padding: 0; border: 0; background: none; color: var(--muted); font: 500 0.72rem/1.9 var(--font); font-variant-numeric: tabular-nums; cursor: pointer; }
      .transcript-chapter .transcript-time { line-height: inherit; }
      .transcript-segment.is-active .transcript-time { color: var(--accent); }
      @media (prefers-reduced-motion: reduce) { .transcript-segment { transition: none; } }

      .reader-frame-shell { flex: 1 0 24rem; display: flex; padding: 0.5rem 0 0; }

      #reader-frame { display: block; width: 100%; min-height: 24rem; flex: 1 1 auto; border: 0; background: var(--frame); }

      #notification-action-panel {
        display: flex;
        align-items: center;
        gap: 0.5rem;
        margin: 0.5rem 0.75rem 0;
        padding: 0.55rem 0.75rem;
        border-radius: 8px;
        background: var(--hover);
        font-size: 0.85rem;
      }

      #notification-action-panel p { flex: 1 1 auto; margin: 0; }

      /* Settings and Library sheets */
      .sheet {
        position: fixed;
        z-index: 40;
        top: 0;
        right: 0;
        bottom: 0;
        width: min(26rem, 100vw);
        display: block;
        overflow: auto;
        padding: 0 1.25rem 2rem;
        border-left: 1px solid var(--border);
        background: var(--surface);
        box-shadow: var(--shadow);
      }

      #library-panel { width: min(34rem, 100vw); }

      .sheet-header {
        position: sticky;
        top: 0;
        z-index: 1;
        display: flex;
        align-items: center;
        justify-content: space-between;
        margin: 0 -1.25rem 0.5rem;
        padding: 0.9rem 0.75rem 0.75rem 1.25rem;
        border-bottom: 1px solid var(--hairline);
        background: var(--surface);
      }

      .sheet h2, .sheet h3, .sheet legend { margin: 0 0 0.5rem; font-size: 0.8rem; font-weight: 600; color: var(--text-secondary); }
      .sheet-header h2 { margin: 0; font-size: 1rem; font-weight: 650; letter-spacing: -0.005em; color: var(--text); }

      .sheet section, .sheet > details, .settings-group {
        margin: 0;
        padding: 1rem 0;
        border-top: 1px solid var(--hairline);
      }

      .sheet .sheet-header + section, .sheet .sheet-header + .settings-group, .sheet .sheet-header + div { border-top: 0; }

      .sheet > details > summary, .settings-group > h3 {
        margin: 0 0 0.6rem;
        color: var(--text-secondary);
        font-size: 0.8rem;
        font-weight: 600;
      }

      .sheet > details:not([open]) > summary { margin-bottom: 0; }

      .sheet p { margin: 0.35rem 0; color: var(--text-secondary); font-size: 0.82rem; line-height: 1.45; }
      .sheet label { color: var(--text); font-size: 0.85rem; }
      .sheet button { margin: 0.25rem 0.35rem 0.25rem 0; }
      .sheet ol, .sheet ul { padding-left: 1.1rem; }
      .sheet li { margin: 0.25rem 0; }
      .sheet fieldset { margin: 0.75rem 0; padding: 0; border: 0; }
      .sheet legend { padding: 0; }
      .sheet input[type="checkbox"] { margin: 0 0.5rem 0 0; vertical-align: -0.1em; }

      .settings-row, #reading-settings-form > label {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 1rem;
        padding: 0.35rem 0;
      }

      #reading-settings-form > label > input, #reading-settings-form > label > select, .settings-row > select { width: 9.5rem; flex: none; }

      #reading-settings-form > label > input[type="number"] { width: 5.5rem; }
      #reading-settings-form > label > input[maxlength="1"] { width: 2.75rem; text-align: center; }
      #reading-settings-form > button { margin-top: 0.6rem; }
      #reading-settings-status:empty, #reading-preference-status:empty { display: none; }

      #library-content label { display: block; margin: 0.45rem 0; }
      #library-content label > span { display: block; margin-bottom: 0.25rem; color: var(--text-secondary); font-size: 0.8rem; }
      #library-content textarea { min-height: 5rem; }
      #library-content section:first-child { border-top: 0; }

      #settings-content dl { display: grid; grid-template-columns: auto 1fr; gap: 0.35rem 1rem; margin: 0; font-size: 0.82rem; }
      #settings-content dt { color: var(--text-secondary); }
      #settings-content dd { margin: 0; text-align: right; }

      .sync-health { display: grid; gap: 0.6rem; margin-top: 1rem; }
      .sync-health h3, .sync-feed strong, .sync-feed p { margin: 0; }
      .sync-feed { display: grid; gap: 0.35rem; padding: 0.65rem 0.75rem; border: 1px solid var(--hairline); border-radius: 8px; }
      .sync-feed p { color: var(--muted); font-size: 0.8rem; }
      .sync-feed button { justify-self: start; }

      .status-meta { color: var(--muted); }

      #image-zoom-panel { position: fixed; inset: 0; z-index: 60; overflow: auto; padding: 3rem 1rem 1rem; background: rgba(0, 0, 0, 0.92); }
      #close-image-zoom { position: fixed; top: 0.75rem; right: 0.75rem; color: #fff; border-color: rgba(255, 255, 255, 0.3); }
      #zoom-image { display: block; max-width: 100%; max-height: 88vh; margin: auto; }

      /* Cards look (data-look="cards" on .reader-grid): the sidebar, then one page
         that shows the cards of a list or the open story over them, never both.
         data-page says what the page holds: home (the tiles), cards, or list
         (Read It Later keeps its own rows). */
      #look-toggle-button[aria-pressed="true"] { background: var(--sidebar-selected); color: var(--text); }
      #page-sidebar-toggle-button { display: none; }

      .reader-grid[data-look="cards"] #articles-panel { background: var(--grouped); }
      .reader-grid[data-look="cards"][data-page="list"] #articles-panel { background: var(--list); }
      .reader-grid[data-look="cards"] .stream-header { width: 100%; max-width: calc(960px + 3.5rem); margin: 0 auto; padding: 0 1.1rem 0 1.75rem; }
      .reader-grid[data-look="cards"] .stream-title-row { height: 4rem; }
      .reader-grid[data-look="cards"] #articles-heading {
        font-family: var(--reading-font);
        font-size: 1.65rem;
        font-style: italic;
        font-weight: 400;
        letter-spacing: 0;
        line-height: 1.2;
      }
      .reader-grid[data-look="cards"] #articles-list-shell { border-top: 0; }
      .reader-grid[data-look="cards"][data-page="list"] #articles-list { max-width: 46rem; margin: 0 auto; }
      .reader-grid[data-look="cards"][data-page="home"] :is(#articles-list-shell, #article-page-controls, .article-query-controls, #saved-filters,
        #mark-all-as-read-button, #search-button, #article-options-menu, #articles-status) { display: none !important; }

      /* The back button names the list ("‹ Newsletters"). */
      .reader-grid[data-look="cards"] #reader-back-button {
        display: inline-flex;
        align-items: center;
        gap: 0.1rem;
        width: auto;
        max-width: 18rem;
        overflow: hidden;
        padding: 0 0.6rem 0 0.15rem;
        color: var(--accent);
        font-size: 0.875rem;
        line-height: 1.2;
        white-space: nowrap;
      }

      #articles-list.is-cards {
        display: grid;
        grid-template-columns: repeat(auto-fill, minmax(16rem, 1fr));
        gap: 14px;
        align-items: start;
        max-width: calc(960px + 3.5rem);
        margin: 0 auto;
        padding: 0.25rem 1.75rem 1.75rem;
      }
      #articles-list.is-cards > li::before { content: none; }

      .cards-card { position: relative; min-width: 0; overflow: hidden; padding: 0.8rem 0.4rem 0.4rem; border-radius: 12px; background: var(--tile); }
      .cards-card::after { content: ""; position: absolute; top: 0; right: 0; left: 0; height: 3px; background: var(--bar, transparent); }
      .cards-card.is-wide { grid-column: 1 / -1; }
      .cards-card.is-flat { padding-top: 0.4rem; }
      /* Today flows two columns when the page has room for them. */
      .cards-card.is-today.is-wide .cards-card-list { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); grid-template-rows: repeat(var(--rows, 1), auto); grid-auto-flow: column; column-gap: 1.5rem; }
      .cards-card-list > li.is-column-start::before { display: none; }
      .cards-card-list > li { position: relative; break-inside: avoid; }
      .cards-card-list > li + li::before { content: ""; position: absolute; top: 0; right: 0.6rem; left: 0.6rem; border-top: 1px solid var(--hairline); }
      .cards-card-list > li:has(> .is-active)::before,
      .cards-card-list > li:has(> .is-active) + li::before { visibility: hidden; }

      .cards-card > .article-feed-header {
        display: flex;
        align-items: center;
        gap: 0.45rem;
        min-width: 0;
        padding: 0.1rem 0.6rem 0.35rem;
        color: var(--bar, var(--text-secondary));
        font-size: 0.7rem;
        font-weight: 700;
        letter-spacing: 0.07em;
        text-transform: uppercase;
      }
      .cards-card .article-feed-header-button { flex: 1 1 auto; }
      .cards-card .article-feed-header-button::after {
        content: "";
        width: 10px;
        height: 10px;
        flex: none;
        margin-left: auto;
        background: var(--muted);
        -webkit-mask: var(--icon-chevron) center / contain no-repeat;
        mask: var(--icon-chevron) center / contain no-repeat;
      }
      @media (hover: hover) { .cards-card .article-feed-header-button:hover { background: var(--hover); color: inherit; } }
      #articles-list.is-cards > li.article-feed-header,
      #articles-list.is-cards > li.article-feed-header.is-older-header { grid-column: 1 / -1; padding: 0.9rem 0.25rem 0; }
      .cards-card .article-more-button { padding: 0.35rem 0.6rem 0.3rem; }

      .is-cards .article-card { padding: 0.6rem 0.6rem 0.65rem; border-radius: 8px; }
      :is(.is-cards, .is-front-page) .article-card.is-active, :is(.is-cards, .is-front-page) .article-card.is-active:hover { background: var(--accent-soft); }
      .is-cards .article-card-copy { gap: 0; }
      .article-kicker {
        display: block;
        min-width: 0;
        overflow: hidden;
        margin-bottom: 0.3rem;
        color: var(--kicker, var(--muted));
        font-size: 0.64rem;
        font-weight: 700;
        letter-spacing: 0.06em;
        line-height: 1.15;
        text-overflow: ellipsis;
        text-transform: uppercase;
        white-space: nowrap;
      }
      /* Read and unread differ by weight and colour, never by shape. */
      .is-cards .article-title { font-family: var(--reading-font); font-size: 1.04rem; font-weight: 500; line-height: 1.28; letter-spacing: 0; }
      .is-cards .article-card.is-read .article-title { font-weight: 400; }
      :is(.is-cards, .is-front-page) .article-meta { order: 0; gap: 0; margin-top: 0.3rem; }
      :is(.is-cards, .is-front-page) .article-meta > span { margin-left: 0; }
      :is(.is-cards, .is-front-page) .article-meta > span + span::before { content: '·'; margin: 0 0.4rem; }
      :is(.is-cards, .is-front-page) .article-star { position: static; display: inline-block; margin-right: 0.35rem; vertical-align: 0.05em; }

      /* Front Page (smart views in Cards): the view's name between rules, then
         pages of a lead over a grid, on the plain page. The masthead names the
         list, so the stream heading is kept for assistive technology only. */
      .reader-grid[data-look="cards"][data-page="front-page"] #articles-panel { background: var(--list); }
      .reader-grid[data-look="cards"][data-page="front-page"] #articles-status { display: none; }
      .reader-grid[data-look="cards"][data-page="front-page"] #articles-heading {
        position: absolute;
        width: 1px;
        height: 1px;
        overflow: hidden;
        clip-path: inset(50%);
        white-space: nowrap;
      }
      #articles-list.is-front-page { container-type: inline-size; max-width: calc(960px + 3.5rem); margin: 0 auto; padding: 0 1.75rem 2rem; }
      #articles-list.is-front-page > li::before { content: none; }
      .front-page-masthead { margin-bottom: 1.4rem; border-top: 2px solid var(--text); border-bottom: 2px solid var(--text); text-align: center; }
      .front-page-title {
        margin: 0;
        padding: 0.55rem 0 0.5rem;
        border-bottom: 1px solid var(--border);
        font-family: var(--reading-font);
        font-size: 2.4rem;
        font-style: italic;
        font-weight: 400;
        line-height: 1.1;
        overflow-wrap: anywhere;
      }
      .front-page-dateline { margin: 0; padding: 0.5rem 0; color: var(--text-secondary); font-size: 0.68rem; font-weight: 700; letter-spacing: 0.08em; text-transform: uppercase; }
      .front-page + .front-page { margin-top: 1.6rem; padding-top: 1.6rem; border-top: 2px solid var(--text); }
      .front-page-lead:not(:last-child) { margin-bottom: 1.25rem; padding-bottom: 1.25rem; border-bottom: 1px solid var(--border); }
      .front-page-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 1.5rem 1.15rem; align-items: start; }
      .front-page-grid > li, .front-page-lead > li { min-width: 0; }
      /* The story's selection wash reaches past its text without moving it. */
      .is-front-page .front-page-story { display: flex; flex-direction: column; gap: 0.65rem; width: calc(100% + 1rem); margin: -0.5rem; padding: 0.5rem; border-radius: 10px; }
      .front-page-image { display: block; width: 100%; aspect-ratio: 4 / 3; border-radius: 12px; background: var(--hover); object-fit: cover; }
      .front-page-story.is-lead .front-page-image { aspect-ratio: 3 / 2; }
      .front-page-copy { display: flex; flex-direction: column; gap: 0.35rem; min-width: 0; }
      .front-page-story.is-lead .front-page-copy { gap: 0.5rem; }
      .is-front-page .article-kicker { margin-bottom: 0; }
      /* Read stories keep their weight and shape; only the colour quietens. */
      .is-front-page .article-title { font-family: var(--reading-font); font-size: 1.15rem; font-weight: 400; line-height: 1.25; letter-spacing: 0; }
      .front-page-story.is-lead .article-title { font-size: 1.75rem; line-height: 1.15; }
      .front-page-deck {
        display: -webkit-box;
        overflow: hidden;
        -webkit-line-clamp: 3;
        -webkit-box-orient: vertical;
        color: var(--text-secondary);
        font-family: var(--reading-font);
        font-size: 1rem;
        line-height: 1.45;
      }
      .front-page-story.is-read:not(.is-active) .front-page-deck { color: var(--muted); }
      .is-front-page .article-meta { margin-top: 0; }
      /* A wide page is a spread: the lead's picture beside its headline and deck, the grid three across. */
      @container (min-width: 760px) {
        .front-page-title { font-size: 3.25rem; }
        .front-page-grid { grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 1.75rem; }
        .front-page-story.is-lead.has-image { display: grid; grid-template-columns: minmax(0, 58fr) minmax(0, 42fr); gap: 1.5rem; align-items: start; }
        .front-page-story.is-lead.has-image .article-title { font-size: 2.1rem; }
        .front-page-story.is-lead.has-image .front-page-deck { -webkit-line-clamp: 6; font-size: 1.1rem; }
      }

      /* Home: a tile per view, then a tile per folder. */
      .cards-home { flex: 1 1 auto; min-height: 0; overflow: auto; }
      .cards-home-inner { max-width: calc(960px + 3.5rem); margin: 0 auto; padding: 0.25rem 1.75rem 1.75rem; }
      .cards-home-dateline { margin: 0 0 0.85rem; color: var(--muted); font-size: 0.7rem; font-weight: 700; letter-spacing: 0.07em; text-transform: uppercase; }
      .cards-home-views { display: grid; grid-template-columns: repeat(auto-fit, minmax(8.5rem, 1fr)); gap: 12px; margin-bottom: 16px; }
      .cards-home-folders { display: grid; grid-template-columns: repeat(auto-fill, minmax(13rem, 1fr)); gap: 12px; }
      .cards-home-views > li, .cards-home-folders > li { display: flex; min-width: 0; }
      .cards-home-tile, .cards-home-folder {
        width: 100%;
        border: 1px solid transparent;
        border-radius: 12px;
        background: var(--tile);
        color: var(--text);
        text-align: left;
      }
      @media (hover: hover) { .cards-home-tile:hover, .cards-home-folder:hover { background: var(--tile); border-color: var(--border); } }
      .cards-home-tile { height: 5rem; display: flex; flex-direction: column; align-items: flex-start; justify-content: space-between; padding: 0.8rem 0.9rem; }
      .cards-home-tile-icon {
        width: 18px;
        height: 18px;
        background: var(--text-secondary);
        -webkit-mask: var(--icon) center / contain no-repeat;
        mask: var(--icon) center / contain no-repeat;
      }
      .cards-home-tile[data-view-kind="recommended"] { --icon: var(--icon-sparkle); }
      .cards-home-tile[data-view-kind="starred"] { --icon: var(--icon-star); }
      .cards-home-tile[data-view-kind="saved"] { --icon: var(--icon-bookmark); }
      .cards-home-tile[data-view-kind="today"] { --icon: var(--icon-today); }
      .cards-home-tile[data-view-kind="last-7-days"] { --icon: var(--icon-week); }
      .cards-home-tile-title { font-size: 0.9rem; font-weight: 600; }
      .cards-home-folder { position: relative; min-height: 9.5rem; display: flex; flex-direction: column; gap: 0.75rem; overflow: hidden; padding: 1rem 0.9rem 0.85rem; }
      .cards-home-folder::before { content: ""; position: absolute; top: 0; right: 0; left: 0; height: 3px; background: var(--bar); }
      .cards-home-folder-name { color: var(--bar); font-size: 0.7rem; font-weight: 700; letter-spacing: 0.07em; text-transform: uppercase; }
      .cards-home-folder-feeds { display: grid; gap: 0.45rem; }
      .cards-home-folder-feed { display: flex; align-items: center; gap: 0.5rem; min-width: 0; color: var(--text-secondary); font-family: var(--reading-font); font-size: 0.95rem; }
      .cards-home-folder-feed-title { min-width: 0; overflow: hidden; white-space: nowrap; text-overflow: ellipsis; }
      .feed-icon.is-placeholder {
        display: inline-block;
        background: var(--muted);
        -webkit-mask: var(--icon-rss) center / 12px no-repeat;
        mask: var(--icon-rss) center / 12px no-repeat;
      }

      /* Wider than a phone: the page takes the list's and the reader's columns. */
      @media (min-width: 761px) {
        .reader-grid[data-look="cards"] {
          grid-template-columns: minmax(14rem, var(--sidebar-column-width)) 0 minmax(0, 1fr);
          grid-template-areas: "sidebar sidebar-resizer page";
        }
        .reader-grid[data-look="cards"].is-sidebar-collapsed { grid-template-columns: 0 0 minmax(0, 1fr); }
        .reader-grid[data-look="cards"] #articles-panel,
        .reader-grid[data-look="cards"] #reader-panel { grid-area: page; border-right: 0; }
        .reader-grid[data-look="cards"] #stream-column-resizer { display: none; }
        /* Hidden, not removed, so the cards keep their scroll position under a story. */
        .reader-grid[data-look="cards"][data-mobile-pane="reader"] #articles-panel,
        .reader-grid[data-look="cards"]:not([data-mobile-pane="reader"]) #reader-panel { visibility: hidden; }
        .reader-grid[data-look="cards"] #page-sidebar-toggle-button { display: inline-grid; margin: 0 0.35rem 0 -0.55rem; }
      }

      /* Narrow windows: one column at a time, like the iPhone app. */
      @media (max-width: 760px) {
        .reader-grid, .reader-grid.is-sidebar-collapsed {
          grid-template-columns: 1fr;
          grid-template-areas: "pane";
        }

        #feeds-panel, #articles-panel, #reader-panel { grid-area: pane; border-right: 0; display: none; }
        .reader-grid > .column-resizer { display: none; }
        .reader-grid[data-mobile-pane="sidebar"] > #feeds-panel,
        .reader-grid[data-mobile-pane="stream"] > #articles-panel,
        .reader-grid[data-mobile-pane="reader"] > #reader-panel { display: flex; visibility: visible; }

        #stream-back-button, #reader-back-button { display: inline-grid; }
        #sidebar-toggle-button { display: none; }

        .sidebar-top { padding-top: 1rem; }
        .list-button { padding-top: 0.5rem; padding-bottom: 0.5rem; font-size: 0.95rem; }
        .article-card { padding-top: 0.85rem; padding-bottom: 0.9rem; }
        .article-title { font-size: 1rem; }
        .article-preview { font-size: 0.875rem; }

        .reader-copy { padding: 1rem 24px 0; }
        .sheet, #library-panel { width: 100vw; border-left: 0; }

        .reader-grid[data-look="cards"] .stream-header { padding: 0 0.6rem 0 1.4rem; }
        #articles-list.is-cards { grid-template-columns: minmax(0, 1fr); gap: 12px; padding: 0.25rem 0.75rem 1rem; }
        .cards-card.is-today.is-wide .cards-card-list { display: block; }
        .cards-card-list > li.is-column-start::before { display: block; }
        .reader-grid[data-look="cards"] #articles-status { display: none; }
        .cards-home-inner { padding: 0.25rem 0.75rem 1rem; }
        .cards-home-views { grid-template-columns: repeat(3, minmax(0, 1fr)); }
        .cards-home-folder { min-height: 0; }
        .reader-grid[data-look="cards"] #articles-heading { font-size: 1.35rem; }
        #articles-list.is-front-page { padding: 0 1rem 1.25rem; }
        .front-page-title { font-size: 2rem; }
        .front-page-grid { grid-template-columns: minmax(0, 1fr); gap: 1.4rem; }
        .front-page-story.is-lead .article-title { font-size: 1.55rem; }
      }
`;
}
