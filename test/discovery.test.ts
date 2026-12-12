import assert from 'node:assert/strict';
import { test } from 'node:test';
import { storyKind, storyURL, semanticInterests, placeDiscovery, groupCoverage } from '../src/discovery';
import { scoreRecommendation } from '../src/scoring';

const now = '2026-12-12T00:00:00.000Z';
const pick = (id: number) => ({ id: String(id), source: 'source-' + id, title: 'Story ' + id, score: 60,
	explanation: 'An essay', isStarred: false, originalURL: null, receivedAt: now });

test('freshness follows the story, with analysis taking precedence over live sports results', () => {
	const score = (title: string) => scoreRecommendation({ now, receivedAt: '2026-12-09T00:00:00.000Z',
		kind: storyKind(title, null), isStarred: false, itemSignals: {}, sampleCount: 0 }).score;
	assert.ok(score('Final score') < score('Club announces changes'));
	assert.ok(score('Club announces changes') < score('Analysis of the final score'));
	assert.ok(score('Systematic review') > score('Analysis of the final score'));
	assert.equal(storyKind('How to build a table', 1400), 'evergreen');
	assert.equal(storyKind('Untitled', null), 'ordinary');
});

test('separate semantic neighbors cover multiple interests, exclude self and respect negative examples', () => {
	const history = ['Barbell programming', 'TSMC fabrication', 'Cycling'].map((title, i) => ({
		itemId: String(i), title, text: null, eventType: i === 2 ? 'not_interested' : 'star', occurredAt: now,
	}));
	const match = semanticInterests([], history, now);
	assert.ok(match({ title: 'Semiconductor chip' }).boost > 0);
	assert.ok(match({ title: 'Squat hypertrophy' }).boost > 0);
	assert.ok(match({ title: 'Bicycle' }).boost < 0);
	assert.equal(match({ itemId: '1', title: 'Semiconductor chip' }).boost, 0);
	assert.equal(match({ title: '' }).boost, 0);
});

test('related vocabulary is learned from shared contexts outside anchor topics', () => {
	const pool = ['sourdough', 'levain'].flatMap(term => ['tips', 'lesson'].map(word => ({ title: term + ' fermentation bakery ' + word })));
	const match = semanticInterests(pool, [{ itemId: 'x', title: 'Sourdough', occurredAt: now, eventType: 'star', text: '' }], now);
	assert.ok(match({ title: 'Levain' }).boost > 0);
});

test('coverage strips tracking, preserves identity parameters, and avoids recurring titles and numbered stories', () => {
	assert.equal(storyURL('https://example.com/a/?utm_campaign=test'), storyURL('http://www.example.com/a#test'));
	assert.notEqual(storyURL('https://site.com/?p=1'), storyURL('https://site.com/?p=2'));
	assert.equal(storyURL('javascript:alert(1)'), null);
	assert.equal(storyURL('https://news.google.com/articles/abc'), null);
	assert.equal(storyURL('https://example.org/redirect?to=news'), null);
	const same = 'Lunar spacecraft completes historic polar landing';
	assert.equal(groupCoverage([pick(1),pick(2)].map(item => ({ ...item, title: same }))).length, 1);
	const tracked = [pick(1), pick(2)].map(item => ({
		...item, title: same, originalURL: 'https://example.org/' + item.id + (item.id === '1' ? '?utm_source=feed' : ''),
	}));
	assert.equal(groupCoverage(tracked).length, 1);
	assert.equal(groupCoverage(tracked.toReversed()).length, 1);
	for (const title of ['Weekly roundup', same + ' episode', 'Morning Briefing']) {
		assert.equal(groupCoverage([pick(1),pick(2)].map(item => ({ ...item, title }))).length, 2);
	}
	assert.equal(groupCoverage([pick(1),pick(2)].map(item => ({ ...item, title: same + item.id }))).length, 2);
});

test('discovery is stable across refreshes, no more than one per ten and never filler', () => {
	const run = (count: number) => placeDiscovery(Array.from({ length: count }, (_, i) => pick(i)), new Set(['16', '17', '18']), now);
	assert.deepEqual(run(20), run(20));
	assert.deepEqual(run(20).flatMap((s, i) => s.discovery?.exploring ? [i] : []), [4, 14]);
	assert.ok(run(9).every(s => !s.discovery));
	assert.equal(new Set(run(20).map(s => s.id)).size, 20);
});
