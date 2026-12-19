import type { StoryCadence } from './followed-stories';

interface Credit {
	itemId: string;
	source: string;
	title: string;
	originalURL?: string | null;
	publishedAt: string;
}

interface PickStory {
	id: string;
	readerId: string;
	source: string;
	title: string;
	originalURL: string | null;
	isRead: boolean;
	estimatedMinutes: number;
	matchedTopics: string[];
	explanation: string;
	followedStoryTitle?: string;
	discovery: { coverage: { id: string; source: string; url: string | null }[] };
}

interface Edition {
	date: string;
	budgetMinutes: number;
	totalNewArticles: number;
	totalSources: number;
	completedCount: number;
	totalCount: number;
	estimatedMinutes: number;
	isCaughtUp: boolean;
	completedAt: string | null;
	sections: { lead: PickStory | null; worthKnowing: PickStory[]; unexpected: PickStory | null; forLater: PickStory[] };
}

interface Story {
	id: string;
	title: string;
	cadence: StoryCadence;
	status: 'active' | 'paused' | 'resolved';
	keywords: string[];
	latestUpdateAt: string | null;
	newUpdatesCount: number;
}

interface Timeline {
	story: Story;
	openQuestions: (Pick<Credit, 'itemId' | 'source' | 'publishedAt'> & { text: string })[];
	events: (Omit<Credit, 'publishedAt'> & { readerId: string; receivedAt: string; milestoneKind: string; keyExcerpt: string })[];
	recapCount: number;
}

interface BestLink {
	url: string;
	domain: string;
	title: string;
	isSaved: boolean;
	recommendationCount: number;
	firstLinkedBy: { source: string };
	citations: { itemId: string; itemTitle: string; source: string; receivedAt: string; contextSnippet: string | null }[];
}

interface Adapter {
	baseUrl: string;
	createNode(tag: string, options: object): any;
	json(path: string, init?: RequestInit): Promise<any>;
	save(url: string, story?: PickStory): Promise<string | false>;
	open(nativeId: string, readerId?: string, keyboard?: boolean): void;
	normalize(id: string): string;
	message(text: string, tone?: string): void;
	list: any;
	menu: any;
	reader: any;
	storage: { getItem(key: string): string | null; setItem(key: string, value: string): void };
	resetScroll(): void;
}

// Serialized into the browser runtime. All copy, including quotes and excerpts,
// goes through createNode's textContent path. Only checked URLs become links.
export function createEditorial(ui: Adapter) {
	const views = [
		{ id: 'edition', title: 'Daily Edition' }, { id: 'best-links', title: 'Best Links' }, { id: 'stories', title: 'Stories' },
	].map(view => ({ ...view, kind: view.id, streamId: view.id, section: 'views', unreadCount: -1 }));
	const cadences: Record<StoryCadence, string> = {
		material_changes: 'Material Changes', weekly_edition: 'Weekly Edition', release_only: 'Releases Only', until_resolved: 'Until Resolved',
	};
	const budgetKey = 'pigeon.browser.edition-budget';
	let budget = 15;
	try {
		const stored = Number(ui.storage.getItem(budgetKey));
		if ([5, 15, 30].includes(stored)) budget = stored;
	} catch { /* Private browsing may disable storage. */ }
	let days = 14;
	let view = '';
	let timelineId = '';
	let request = 0;
	let session = 0;
	let writing = false;
	let selected: { nativeId: string; title: string } | undefined;
	let contextRequest = 0;
	let comparison: Promise<void> | undefined;
	let edition: Edition | undefined;
	let core: PickStory[] = [];
	let navigation: { id: string; readerId: string; button: any }[] = [];
	const pendingSaves = new Set<string>();
	const savedKeys = new Set<string>();
	// The server can remove tracking parameters or canonicalize video links.
	const canonicalUrls = new Map<string, string>();
	const storyWrites = new Map<string, Promise<void>>();
	let storyCards: any;

	function node(tag: string, text = '', style = '', attributes = {}) {
		return ui.createNode(tag, { text, classNames: style.split(' '), attributes });
	}
	function button(label: string, action: () => void, style = '') {
		const control = node('button', label, style, { type: 'button' });
		control.addEventListener('click', action);
		return control;
	}
	function date(value: string, time = false) {
		const instant = new Date(value);
		return Number.isFinite(instant.getTime()) ? instant.toLocaleString(undefined, {
			month: 'short', day: 'numeric', year: 'numeric', ...(time ? { hour: 'numeric', minute: '2-digit' } as const : {}),
		}) : '';
	}
	function capitalized(value: string) { return value.charAt(0).toUpperCase() + value.slice(1); }
	function count(n: number, noun: string) { return n + ' ' + noun + (n === 1 ? '' : 's'); }
	function http(value?: string | null) {
		try {
			const url = new URL(value || '');
			if (['http:', 'https:'].includes(url.protocol) && !url.username && !url.password) return url.href;
		} catch { /* No usable external address. */ }
		return '';
	}
	function link(label: string, url: string, style = '') {
		return node('a', label, style, { href: url, target: '_blank', rel: 'noopener noreferrer' });
	}
	function credit(item: Pick<Credit, 'source' | 'itemId' | 'originalURL'>, label = item.source) {
		const url = http(item.originalURL);
		return url ? link(label, url, 'ed-credit') : button(label, () => ui.open(item.itemId), 'ed-credit');
	}
	function write(path: string, body: object, method = 'POST') {
		return ui.json('/api/v1/' + path, { method, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
	}
	function group() { return node('div', '', 'ed-actions'); }
	function chips(items: string[]) {
		const row = group();
		for (const text of items) row.append(node('span', text, 'ed-chip'));
		return row;
	}
	function segments(label: string, choices: number[], unit: string, current: number, change: (value: number) => void) {
		const row = node('div', '', 'segmented', { role: 'group', 'aria-label': label });
		for (const value of choices) {
			const choice = button(value + ' ' + unit, () => { if (current !== value) change(value); });
			choice.setAttribute('aria-pressed', String(current === value));
			row.append(choice);
		}
		return row;
	}
	// This function runs in the serialized browser script. Match canonicalizeOutboundUrl
	// in link-extraction.ts for comparison only, keeping the original save request intact.
	const tracking = new Set([
		'fbclid', 'gclid', 'mc_cid', 'mc_eid', 'ref', 'ref_src', 'ref_url', 'source', 'si', 's', 'igshid',
		'mkt_tok', 'oly_enc_id', 'oly_anon_id', 'vero_id', 'trk', 'ck_subscriber_id', 'campaign_id', 'email_id',
	]);
	function saveKey(address: string) {
		const checked = http(address);
		if (!checked) return '';
		const url = new URL(checked);
		url.hostname = url.hostname.replace(/^www\./, '').replace(/\.$/, '');
		url.hash = '';
		for (const key of new Set(url.searchParams.keys())) {
			const name = key.toLowerCase();
			if (name.startsWith('utm_') || tracking.has(name)) url.searchParams.delete(key);
		}
		url.searchParams.sort();
		url.pathname = url.pathname.replace(/\/+$/, '') || '/';
		return canonicalUrls.get(url.href) || url.href;
	}
	function renderSave(control: any) {
		const key = saveKey(control.dataset.saveUrl);
		const pending = pendingSaves.has(key);
		control.disabled = pending || savedKeys.has(key);
		control.textContent = pending ? 'Saving...' : control.disabled ? 'Saved' : control.dataset.saveLabel;
	}
	function updateSaves() {
		for (const control of ui.list.querySelectorAll('button')) {
			if (control.dataset.saveUrl) renderSave(control);
		}
	}
	function save(url: string, label: string, story?: PickStory) {
		// Email-only issues are stored under the same deep link returned on removal.
		const address = url || (story
			? new URL('/?article=' + encodeURIComponent(ui.normalize(story.readerId)), ui.baseUrl).href : '');
		const control = button(label, async () => {
			const key = saveKey(address);
			if (pendingSaves.has(key) || savedKeys.has(key)) return;
			const owner = session;
			pendingSaves.add(key);
			updateSaves();
			const saved = await ui.save(address, story).catch(() => false as const);
			if (session !== owner) return;
			pendingSaves.delete(key);
			if (saved) {
				const canonical = saveKey(saved) || key;
				if (canonical !== key) canonicalUrls.set(key, canonical);
				savedKeys.add(canonical);
			}
			updateSaves();
		});
		control.dataset.saveUrl = address;
		control.dataset.saveLabel = label;
		renderSave(control);
		return control;
	}

	// Reuse a pending batch across list redraws while bodies arrive. Never use
	// a previous page's response to populate a different set of cards.
	let badgeKey = '';
	let batches: Promise<any>[] = [];
	function badges(cards: { id: string; node: any }[]) {
		const ids = [...new Set(cards.map(card => card.id).filter(Boolean))];
		const key = JSON.stringify(ids);
		if (key !== badgeKey) {
			badgeKey = key;
			batches = [];
			for (let i = 0; i < ids.length; i += 50) {
				batches.push(write('whats-new/batch', { itemIds: ids.slice(i, i + 50) }));
			}
		}
		for (const batch of batches) void batch.then(({ items }) => {
			if (badgeKey !== key || !batches.includes(batch)) return;
			for (const card of cards) {
				const badge = items?.[card.id];
				const text = badge?.isMostlyRepeated ? 'Mostly repeated' :
					badge?.newDevelopmentsCount > 0 ? badge.newDevelopmentsCount + ' new since you read' : '';
				if (text) card.node.append(node('span', text, 'ed-badge'));
			}
		}).catch(() => { /* Optional context never blocks a list. */ });
	}

	const context = node('div', '', 'ed-context');
	const followPanel = node('div', '', 'ed-follow');
	ui.reader.append(followPanel, context);
	const followButton = button('Follow Story', () => {
		if (!selected) return;
		ui.menu.open = false;
		followForm(followPanel, selected);
	}, 'menu-item');
	(ui.menu.querySelectorAll('div')[0] || ui.menu).append(followButton);

	function reader(item?: typeof selected) {
		followButton.disabled = !item;
		if (item?.nativeId === selected?.nativeId) return;
		selected = item;
		const token = ++contextRequest;
		comparison = undefined;
		context.replaceChildren();
		followPanel.replaceChildren();
		if (!item) return;
		const detail = ui.json('/api/v1/items/' + encodeURIComponent(item.nativeId) + '/whats-new').then(result => {
			const { hasPriorReading, baseline, newDevelopments, repeatedCount, repeatedItems } = result;
			if (token !== contextRequest || !hasPriorReading || !baseline || !(newDevelopments.length || repeatedCount)) return;
			const card = node('details', '', 'ed-inset');
			card.open = true;
			card.append(node('summary', 'Since you last read about this'),
				node('p', 'Last read “' + baseline.title + '” (' + baseline.source + ') · ' + date(baseline.readAt), 'ed-meta'));
			const list = node('ul');
			for (const development of newDevelopments) {
				const entry = node('li');
				entry.append(node('span', capitalized(development.kind), 'ed-kicker'), node('p', development.text), credit(development));
				list.append(entry);
			}
			if (newDevelopments.length) card.append(list);
			if (repeatedCount > 0) {
				const repeated = node('details');
				repeated.append(node('summary', count(repeatedCount, 'other article') + ' covered information you’ve already seen.'));
				for (const source of repeatedItems) repeated.append(credit(source, source.title + ' · ' + source.source));
				card.append(repeated);
			}
			context.append(card);
		}).catch(() => { /* Reading stays available when context is offline. */ });
		// Recording the open first would make this article part of its own
		// history. Give the comparison a head start, bounded on slow networks.
		comparison = new Promise<void>(resolve => {
			const timer = setTimeout(resolve, 1500);
			void detail.then(() => { clearTimeout(timer); resolve(); });
		}).then(() => { if (token === contextRequest) comparison = undefined; });
	}

	const progress = node('p', '', 'ed-meta', { role: 'status' });
	const meter = node('progress', '', '', { 'aria-label': 'Edition progress' });
	const banner = node('p', 'You’re caught up', 'ed-banner');
	function updateProgress() {
		if (!edition) return;
		progress.textContent = edition.completedCount + ' of ' + edition.totalCount + ' read';
		meter.max = edition.totalCount || 1;
		meter.value = edition.completedCount;
		banner.hidden = !(edition.isCaughtUp || edition.completedCount >= edition.totalCount);
	}
	function readChanged(readerId: string, read: boolean) {
		const story = core.find(item => ui.normalize(item.readerId) === readerId);
		if (!edition || !story || story.isRead === read) return;
		story.isRead = read;
		edition.completedCount += read ? 1 : -1;
		edition.isCaughtUp = !!edition.completedAt || edition.completedCount === edition.totalCount;
		updateProgress();
	}
	function headline(id: string, readerId: string, title: string) {
		const control = button(title, () => ui.open(id, readerId), 'ed-headline');
		control.setAttribute('data-item-id', ui.normalize(readerId));
		navigation.push({ id, readerId, button: control });
		return control;
	}
	function renderEdition(page: any, data: Edition) {
		edition = data;
		const { lead, worthKnowing, unexpected, forLater } = data.sections;
		core = [...(lead ? [lead] : []), ...worthKnowing, ...(unexpected ? [unexpected] : [])];
		const masthead = node('header', '', 'ed-masthead');
		masthead.append(node('h2', new Date(data.date).toLocaleDateString(undefined, {
			weekday: 'long', month: 'long', day: 'numeric', timeZone: 'UTC',
		})), node('p', count(data.totalNewArticles, 'new article') + ' from ' + count(data.totalSources, 'publication')),
		node('p', data.totalCount + ' worth your time · ' + data.estimatedMinutes + ' min'), meter, progress);
		updateProgress();
		const actions = group();
		actions.append(segments('Reading budget', [5, 15, 30], 'min', budget, value => {
			budget = value;
			try { ui.storage.setItem(budgetKey, String(value)); } catch { /* Keep the in-memory preference. */ }
			void load();
		}), button('Refresh', () => void load(true)));
		const finish = button('Finish Edition', () => void mutate(async () => {
			const completed = await write('edition/complete', { date: data.date, budget: data.budgetMinutes });
			if (edition === data) {
				data.completedAt = completed.completedAt;
				data.isCaughtUp = completed.isCaughtUp;
				updateProgress();
				finish.disabled = true;
			}
		}));
		finish.disabled = !!data.completedAt;
		actions.append(finish);
		page.append(banner, masthead, actions);
		const cards: { id: string; node: any }[] = [];
		function section(title: string, stories: PickStory[], style = '') {
			if (!stories.length) return;
			const block = node('section', '', style);
			const grid = node('div', '', 'ed-grid');
			block.append(node('h3', title), grid);
			for (const story of stories) {
				const card = node('article', '', 'ed-piece');
				const open = headline(story.id, story.readerId, story.title);
				card.append(node('span', [story.followedStoryTitle, story.source].filter(Boolean).join(' · '), 'ed-kicker'),
					open, node('p', story.explanation), node('p', story.estimatedMinutes + ' min', 'ed-meta'));
				if (story.matchedTopics?.length) card.append(chips(story.matchedTopics));
				const alternatives = group();
				for (const other of story.discovery?.coverage || []) {
					alternatives.append(credit({ ...other, itemId: other.id, originalURL: other.url }));
				}
				if (alternatives.childElementCount) card.append(node('p', 'Also covered by', 'ed-meta'), alternatives);
				if (style === 'ed-later') card.append(save(http(story.originalURL), 'Save for Later', story));
				cards.push({ id: story.id, node: card });
				grid.append(card);
			}
			page.append(block);
		}
		section('The big story', lead ? [lead] : [], 'ed-lead');
		section('Worth knowing', worthKnowing);
		section('Something unexpected', unexpected ? [unexpected] : [], 'ed-discovery');
		section('For later', forLater, 'ed-later');
		badges(cards);
	}

	function renderLinks(page: any, links: BestLink[]) {
		page.append(segments('Time frame', [7, 14, 30], 'days', days, value => { days = value; void load(); }));
		if (!links.length) page.append(node('p', 'Links recommended by two or more publications will appear here as your newsletters and RSS feeds arrive.'));
		for (const piece of links) {
			const card = node('article', '', 'ed-piece');
			const url = http(piece.url);
			card.append(node('span', 'Recommended by ' + piece.recommendationCount + ' publications', 'ed-kicker'),
				url ? link(piece.title, url, 'ed-headline') : node('h3', piece.title),
				node('p', 'First linked by ' + piece.firstLinkedBy.source + ' · ' + piece.domain, 'ed-meta'));
			if (url) {
				if (piece.isSaved) savedKeys.add(saveKey(url));
				card.append(save(url, 'Save'));
			}
			const commentary = node('details');
			commentary.append(node('summary', 'What Writers Said'));
			for (const citation of piece.citations) {
				const quote = node('blockquote');
				quote.append(node('span', citation.source + ' · ' + date(citation.receivedAt), 'ed-meta'));
				if (citation.contextSnippet) quote.append(node('p', citation.contextSnippet));
				quote.append(button('Open Issue', () => ui.open(citation.itemId), 'ed-credit'));
				commentary.append(quote);
			}
			card.append(commentary);
			page.append(card);
		}
	}

	function cadence(value: StoryCadence, change?: (next: StoryCadence) => void) {
		const select = node('select', '', '', { 'aria-label': 'Cadence' });
		for (const [key, label] of Object.entries(cadences)) select.append(node('option', label, '', { value: key }));
		select.value = value;
		if (change) select.addEventListener('change', () => change(select.value));
		return select;
	}
	function followForm(panel: any, seed?: typeof selected) {
		const form = node('form', '', 'ed-inset');
		const title = node('input', '', '', { minlength: 3, maxlength: 120, 'aria-label': 'Story Title' });
		title.value = seed?.title.slice(0, 120) || '';
		title.required = !seed;
		const keywords = node('input', '', '', { 'aria-label': 'Keywords', placeholder: 'Optional, separated by commas' });
		const frequency = cadence('material_changes');
		for (const [name, control] of [['Story Title', title], ['Keywords', keywords], ['Cadence', frequency]]) {
			const label = node('label', name);
			label.append(control);
			form.append(label);
		}
		const status = node('p', '', 'ed-meta', { role: 'status' });
		const submit = node('button', 'Follow Story', '', { type: 'submit' });
		const actions = group();
		actions.append(submit, button('Cancel', () => { panel.replaceChildren(); }));
		form.append(actions, status);
		form.addEventListener('submit', async (event: Event) => {
			event.preventDefault();
			if (submit.disabled) return;
			const owner = session;
			const fields = [title, keywords, frequency];
			const submitted = fields.map(field => field.value);
			const name = title.value.trim();
			const terms = keywords.value.split(',').map((term: string) => term.trim()).filter(Boolean);
			submit.disabled = true;
			status.textContent = 'Following…';
			try {
				await write('stories', { ...(seed ? { fromItemId: seed.nativeId } : {}), ...(name ? { title: name } : {}),
					...(terms.length ? { keywords: terms } : {}), cadence: frequency.value });
				if (session !== owner) return;
				status.textContent = '';
				submit.disabled = false;
				if (panel.querySelectorAll('form')[0] === form && fields.every((field, i) => field.value === submitted[i])) {
					panel.replaceChildren();
				}
				ui.message('Story followed.');
				if (view === 'stories' && !timelineId) void load();
			} catch {
				status.textContent = 'Could not follow this story. Check your connection and supply up to 10 specific keywords of 2–60 characters.';
				submit.disabled = false;
			}
		});
		panel.replaceChildren(form);
		title.focus();
	}
	function renderStories(page: any, stories: Story[]) {
		page.replaceChildren();
		if (!stories.length) page.append(node('p', 'Follow a story here or from an article to see how it unfolds across your subscriptions.'));
		for (const status of ['active', 'paused', 'resolved']) {
			const group = stories.filter(story => story.status === status);
			if (!group.length) continue;
			page.append(node('h3', capitalized(status)));
			for (const story of group) {
				const card = node('article', '', 'ed-piece');
				card.append(button(story.title, () => { timelineId = story.id; void load(); }, 'ed-headline'));
				if (story.newUpdatesCount) card.append(node('span', count(story.newUpdatesCount, 'new update'), 'ed-badge'));
				card.append(node('p', cadences[story.cadence] + ' · ' +
					(story.latestUpdateAt ? date(story.latestUpdateAt, true) : 'No coverage yet'), 'ed-meta'));
				page.append(card);
			}
		}
	}
	function back() { timelineId = ''; void load(); }
	function renderTimeline(page: any, timeline: Timeline) {
		const { story, events, openQuestions, recapCount } = timeline;
		const owner = session;
		const path = 'stories/' + encodeURIComponent(story.id);
		// Only the last queued write refreshes the timeline. A failed write
		// reports its error but must not prevent the next action from running.
		function enqueue(operation: () => Promise<void>) {
			const previous = storyWrites.get(story.id) ?? Promise.resolve();
			const current = previous.then(async () => {
				if (owner !== session) return;
				try { await operation(); }
				catch { if (owner === session) ui.message('Could not save your change. Try again.', 'error'); }
			});
			storyWrites.set(story.id, current);
			return current.then(async () => {
				if (storyWrites.get(story.id) !== current) return;
				storyWrites.delete(story.id);
				if (story.id === timelineId) await load();
			});
		}
		const patch = (fields: object) => enqueue(() => write(path, fields, 'PATCH'));
		const controls = group();
		const frequency = cadence(story.cadence, next => { void patch({ cadence: next }); });
		controls.append(frequency, button('Mark Caught Up', () => void patch({ markViewed: true })),
			story.status === 'active' ? button('Pause', () => void patch({ status: 'paused' })) :
				button('Resume', () => void patch({ status: 'active' })));
		if (story.status !== 'resolved') controls.append(button('Mark Resolved', () => void patch({ status: 'resolved' })));
		const confirmation = node('div');
		controls.append(button('Delete', () => confirmation.replaceChildren(node('p', 'Stop following and delete this story?'),
			button('Confirm Delete', () => void enqueue(async () => {
				await ui.json('/api/v1/' + path, { method: 'DELETE' });
				if (owner === session && story.id === timelineId) back();
			})), button('Cancel', () => confirmation.replaceChildren()))));
		page.append(button('All Stories', back, 'ed-credit'), node('h2', story.title), chips(story.keywords),
			node('p', count(story.newUpdatesCount, 'new update') + ' · ' + story.status, 'ed-meta'), controls, confirmation);
		if (openQuestions.length) {
			const questions = node('aside', '', 'ed-inset');
			questions.append(node('h3', 'Open questions'));
			for (const question of openQuestions) questions.append(node('p', question.text),
				button(question.source + ' · ' + date(question.publishedAt), () => ui.open(question.itemId), 'ed-credit'));
			page.append(questions);
		}
		page.append(node('h3', 'Story timeline'));
		if (!events.length) page.append(node('p', 'Matching articles will appear here as they arrive.'));
		let hide = story.cadence === 'material_changes' || story.cadence === 'release_only';
		const toggle = button('', () => { hide = !hide; draw(); });
		const timelineList = node('ol', '', 'ed-timeline');
		function draw() {
			toggle.textContent = (hide ? 'Show ' : 'Hide ') + count(recapCount, 'recap');
			toggle.setAttribute('aria-expanded', String(!hide));
			navigation = [];
			timelineList.replaceChildren();
			for (const event of events) {
				if (hide && event.milestoneKind === 'recap') continue;
				const entry = node('li', '', 'ed-piece');
				entry.append(node('span', capitalized(event.milestoneKind), 'ed-kicker'),
					node('p', event.source + ' · ' + date(event.receivedAt), 'ed-meta'),
					headline(event.itemId, event.readerId, event.title), node('p', event.keyExcerpt));
				timelineList.append(entry);
			}
		}
		if (recapCount) page.append(toggle);
		draw();
		page.append(timelineList);
	}

	async function mutate(operation: () => Promise<void>) {
		if (writing) return;
		const owner = session;
		writing = true;
		try { await operation(); }
		catch { if (session === owner) ui.message('Could not save your change. Try again.', 'error'); }
		finally { if (session === owner) writing = false; }
	}
	async function load(refresh = false) {
		const token = ++request;
		if (view !== 'stories' || timelineId) storyCards = undefined;
		const page = storyCards || node('li', '', 'ed-page');
		edition = undefined;
		core = [];
		navigation = [];
		badgeKey = '';
		// Keep the draft and keyboard focus intact when only the cards change.
		const refreshingCards = !!storyCards;
		if (!refreshingCards) {
			ui.resetScroll();
			ui.list.replaceChildren(node('li', 'Loading…', 'ed-page', { role: 'status' }));
		}
		try {
			const path = view === 'edition' ? 'edition?budget=' + budget + (refresh ? '&refresh=1' : '') :
				view === 'best-links' ? 'best-links?days=' + days + '&limit=30&minSources=2' :
				timelineId ? 'stories/' + encodeURIComponent(timelineId) + '/timeline' : 'stories';
			const data = await ui.json('/api/v1/' + path);
			if (token !== request) return;
			if (view === 'edition') renderEdition(page, data);
			else if (view === 'best-links') renderLinks(page, data.links);
			else if (timelineId) renderTimeline(page, data);
			else {
				if (!storyCards) {
					const panel = node('div', '', 'ed-follow');
					storyCards = node('div');
					page.append(button('+ Follow Story', () => followForm(panel)), panel, storyCards);
				}
				renderStories(storyCards, data.stories);
			}
		} catch {
			if (token !== request) return;
			page.replaceChildren(node('p', 'Could not load this view. Check your connection and try again.', '', { role: 'status' }),
				button('Try Again', () => void load()));
			if (timelineId) page.append(button('All Stories', back));
		}
		if (!refreshingCards) ui.list.replaceChildren(page);
	}
	return {
		views, badges, reader, readChanged, http,
		beforeRead: (id?: string) => id && selected?.nativeId === id ? comparison : undefined,
		isView: (id: string) => views.some(candidate => candidate.id === id),
		async enter(id: string) {
			request++;
			timelineId = '';
			view = id;
			storyCards = undefined;
			badgeKey = '';
			batches = [];
			navigation = [];
			edition = undefined;
			core = [];
			if (view) await load();
		},
		reload: () => { if (!writing && view) return load(); },
		move(id: string, direction: number) {
			const current = navigation.findIndex(entry => ui.normalize(entry.readerId) === id);
			const next = navigation[current < 0 ? (direction > 0 ? 0 : navigation.length - 1) : current + direction];
			if (!next) return false;
			next.button.scrollIntoView?.({ block: 'nearest' });
			ui.open(next.id, next.readerId, true);
			return true;
		},
		highlight(id: string) {
			for (const entry of navigation) entry.button.classList.toggle('is-active', ui.normalize(entry.readerId) === id);
		},
		forgetSave(url: string) {
			savedKeys.delete(saveKey(url));
			updateSaves();
		},
		reset() {
			session++;
			writing = false;
			pendingSaves.clear();
			savedKeys.clear();
			canonicalUrls.clear();
			storyWrites.clear();
			reader();
			void this.enter('');
		},
	};
}
