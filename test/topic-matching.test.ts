import * as assert from 'node:assert/strict';
import { test } from 'node:test';

import {
	buildTopicProfile,
	extractTopicFeatures,
	scoreTopics,
	scoreTopicPool,
	matchMonitoredTopics,
} from '../src/topic-matching';

const NOW = '2026-09-15T12:00:00.000Z';

test('monitored topics use token boundaries, aliases, and phrases beyond the headline prefix', () => {
	assert.deepEqual(
		matchMonitoredTopics(
			{ title: 'A guide to choosing a home gym for a paid newsletter', text: null },
			['home   gyms', 'AI'],
		),
		[{ key: 'home gym', label: 'home   gyms' }],
	);
	assert.deepEqual(
		matchMonitoredTopics({ title: 'Artificial Intelligence changes chip design', text: null }, ['AI']),
		[{ key: 'ai', label: 'AI' }],
	);
	assert.deepEqual(
		matchMonitoredTopics({ title: 'Paid newsletter operations', text: null }, ['AI']),
		[],
	);
});

test('dotted A.I. aliases match symmetrically without joining sentence initials or hostnames', () => {
	for (const title of ['A.I. reshapes healthcare', 'A.I reshapes healthcare', 'Applied a.i. research', 'Applied Ａ．Ｉ． research', 'A.I.-powered robotics']) {
		assert.deepEqual(matchMonitoredTopics({ title }, ['AI']), [{ key: 'ai', label: 'AI' }], title);
	}
	for (const title of ['AI reshapes healthcare', 'Artificial intelligence reshapes healthcare']) {
		assert.deepEqual(matchMonitoredTopics({ title }, ['A.I.']), [{ key: 'ai', label: 'A.I.' }], title);
	}
	for (const title of ['A. I. Smith discusses healthcare', 'A sentence ends with a. I begin another.', 'A.Ignite healthcare', 'Visit a.i.example.com', 'Contact a.i.user@example.com', 'Contact a.i@example.com', 'Contact a.i.@example.com', 'Visit user@a.i', 'Contact a.i+garden@example.com', 'Contact a.i-garden@example.com', 'Contact \"a.i\"@example.com', 'Paid newsletter operations']) {
		assert.deepEqual(matchMonitoredTopics({ title }, ['AI']), [], title);
	}
	const profile = buildTopicProfile([{ itemId: 'dotted-ai', eventType: 'star', occurredAt: NOW,
		title: 'A.I. research advances', text: null }], NOW);
	assert.ok(scoreTopics({ title: 'Artificial intelligence research' }, [], profile).learnedMatches.includes('AI'));
});

test('long unbroken topic tokens retain bounded features and neighboring dotted acronyms', () => {
	const token = 'q'.repeat(2_000);
	assert.deepEqual([...extractTopicFeatures({ title: null, text: token })], [token]);
	assert.deepEqual([...extractTopicFeatures({ title: null, text: token + 'A.I. research' })], [token],
		'text past the bounded excerpt does not become a topic');
	for (const prefix of [
		'q'.repeat(1_700),
		'https://example.com/' + 'abcdef0123456789'.repeat(100),
		'q'.repeat(1_700) + '@',
	]) {
		assert.deepEqual(matchMonitoredTopics({ title: null, text: `${prefix}; A.I.-powered robotics` }, ['AI']),
			[{ key: 'ai', label: 'AI' }], 'an adjacent long token does not swallow the acronym');
	}
});

test('email token boundaries preserve quoted and punctuated addresses without hiding a separate acronym', () => {
	for (const address of [
		'a.i+garden@example.com', 'a.i-garden@example.com', '"a.i"@example.com',
		'"a.i garden"@example.com', '"a.i@example.com"',
		'q'.repeat(1_600) + '.a.i+garden@example.com',
	]) {
		assert.deepEqual(matchMonitoredTopics({ title: null, text: `Contact (${address}), about gardening.` }, ['AI']), [], address);
		assert.deepEqual(matchMonitoredTopics({ title: null, text: `Contact (${address}); A.I.-powered robotics.` }, ['AI']),
			[{ key: 'ai', label: 'AI' }], address);
	}
	for (const wrapper of ["'", '+', '-', 'café', '東京']) {
		assert.deepEqual(matchMonitoredTopics({ title: null, text: `Contact ${wrapper}"a.i"@example.com${wrapper} about gardens.` }, ['AI']), [],
			'quoted local parts do not inherit an unquoted local-part boundary');
	}
});

test('topic markup stripping preserves first-opening through next-closing semantics and unmatched text', () => {
	for (const text of ['<A.I.<broken> Gardens', '<A.I.\n<broken> Gardens', '<A.I.> Gardens', '<A.I.<>', '<A.I.>']) {
		assert.deepEqual(matchMonitoredTopics({ title: null, text }, ['AI']), [], text);
	}
	for (const text of ['<A.I.<broken> A.I. research', '<unclosed A.I. research', 'A.I.> research', '<>A.I. research', '<<>A.I. research']) {
		assert.deepEqual(matchMonitoredTopics({ title: null, text }, ['AI']), [{ key: 'ai', label: 'AI' }], text);
	}
	assert.deepEqual([...extractTopicFeatures({ title: null, text: '<'.repeat(2_000) })], []);
	assert.deepEqual(matchMonitoredTopics({ title: null, text: '<'.repeat(1_700) + ' A.I. research' }, ['AI']),
		[{ key: 'ai', label: 'AI' }], 'an unmatched opening-marker run preserves the remaining excerpt');
});

test('an empty topic profile returns without scanning candidate text', () => {
	const article = {
		get title(): string {
			throw new Error('title should not be read when no topic signals exist');
		},
		get text(): string {
			throw new Error('text should not be read when no topic signals exist');
		},
	} as unknown as { title: string; text: string };

	assert.deepEqual(
		scoreTopics(article, [], { entries: new Map(), evidenceCount: 0 }),
		{
			monitoredMatches: [],
			learnedMatches: [],
			learnedNegativeMatches: [],
			monitoredBoost: 0,
			learnedBoost: 0,
			evidenceCount: 0,
		},
	);
});

test('repeated deliberate topic signals transfer across publishers and cap per item', () => {
	const repeated = Array.from({ length: 20 }, (_, index) => ({
		itemId: 'liked-ai',
		eventType: 'star',
		occurredAt: NOW,
		title: 'AI research changes software development',
		text: 'AI helps teams reason over data and automate repetitive analysis.',
		id: `duplicate-${index}`,
	}));
	const one = [repeated[0]];
	const repeatedProfile = buildTopicProfile(repeated, NOW);
	const oneProfile = buildTopicProfile(one, NOW);
	const repeatedScore = scoreTopics({ title: 'Fresh AI chip benchmarks', text: 'Processor results.' }, [], repeatedProfile);
	const oneScore = scoreTopics({ title: 'Fresh AI chip benchmarks', text: 'Processor results.' }, [], oneProfile);

	assert.ok(repeatedScore.learnedMatches.includes('AI'));
	assert.ok(repeatedScore.learnedBoost > 3, 'headline topic should beat a ±3 source tie-breaker');
	assert.equal(repeatedScore.learnedBoost, oneScore.learnedBoost);
});

test('distinct liked stories retain a consistent topic, while rejected topics transfer negatively and decay with age', () => {
	const distinctLikes = Array.from({ length: 10 }, (_, index) => ({
		itemId: `liked-${index}`,
		eventType: 'star',
		occurredAt: NOW,
		title: `AI research result ${index}`,
		text: 'A short report about model and chip progress.',
	}));
	const likedProfile = buildTopicProfile(distinctLikes, NOW);
	const likedScore = scoreTopics(
		{ title: 'Hardware advances in artificial intelligence', text: 'New benchmark results.' },
		[],
		likedProfile,
	);
	assert.ok(likedScore.learnedMatches.includes('AI'));
	assert.ok(likedScore.learnedBoost > 3);

	const rejectedProfile = buildTopicProfile([{
		itemId: 'rejected-ai',
		eventType: 'not_interested',
		occurredAt: NOW,
		title: 'AI hype scams',
		text: 'A short report about misleading AI claims.',
	}], NOW);
	const rejectedScore = scoreTopics({ title: 'AI hype analysis', text: null }, [], rejectedProfile);
	assert.ok(rejectedScore.learnedNegativeMatches.includes('AI'));
	assert.ok(rejectedScore.learnedBoost < 0);

	const oldProfile = buildTopicProfile([{
		...distinctLikes[0],
		occurredAt: '2026-03-15T12:00:00.000Z',
	}], NOW);
	const oldScore = scoreTopics({ title: 'Fresh AI chip benchmarks', text: null }, [], oldProfile);
	const freshScore = scoreTopics({ title: 'Fresh AI chip benchmarks', text: null }, [], buildTopicProfile([distinctLikes[0]], NOW));
	assert.ok(oldScore.learnedBoost < freshScore.learnedBoost);
});

test('extractTopicFeatures drops stop words that end in s and keeps series intact', () => {
	const features = [...extractTopicFeatures({ title: 'This does matter in the TV series' })];
	assert.ok(!features.some((feature) => /\b(thi|doe)\b/.test(feature)), features.join(', '));
	assert.ok(features.includes('series'), features.join(', '));
	assert.ok(!features.some((feature) => feature.includes('sery')), features.join(', '));
});

function skip(index: number, title: string, text: string | null = null) {
	return { itemId: `skipped-${index}`, eventType: 'skip', occurredAt: NOW, title, text };
}

test('a skipped headline lowers its topics, from the headline only', () => {
	const profile = buildTopicProfile([skip(0, 'Crypto exchange fees rise', 'Gardening tips for the weekend.')], NOW);
	const crypto = scoreTopics({ title: 'Crypto markets wobble', text: null }, [], profile);
	assert.ok(crypto.learnedBoost < 0, 'the skipped headline topic is marked down');
	const gardening = scoreTopics({ title: 'Gardening in small spaces', text: null }, [], profile);
	assert.equal(gardening.learnedBoost, 0, 'the body of a skipped article was never seen, so it teaches nothing');
});

test('a run of skips is bounded and never outweighs a star on the same topic', () => {
	const skips = Array.from({ length: 200 }, (_, index) => skip(index, `Crypto update ${index}`));
	const skipsOnly = scoreTopics({ title: 'Crypto', text: null }, [], buildTopicProfile(skips, NOW));
	assert.ok(skipsOnly.learnedBoost < 0);
	assert.ok(skipsOnly.learnedBoost >= -3, `skips alone cap at -3 per topic, got ${skipsOnly.learnedBoost}`);

	const star = { itemId: 'starred-crypto', eventType: 'star', occurredAt: NOW,
		title: 'Crypto regulation explained in depth for newcomers', text: 'A long explainer about rules, exchanges and custody.' };
	const withStar = scoreTopics({ title: 'Crypto', text: null }, [], buildTopicProfile([...skips, star], NOW));
	assert.ok(withStar.learnedBoost > 0, `one star beats 200 skips, got ${withStar.learnedBoost}`);
	assert.ok(withStar.learnedMatches.includes('crypto'));
});

test('a saved link raises the topics of what was saved, as strongly as a star', () => {
	const saved = { itemId: 'saved-1', eventType: 'save', occurredAt: NOW,
		title: 'How sourdough fermentation works', text: 'Wild yeast and bacteria in a starter.' };
	const starred = { ...saved, itemId: 'starred-1', eventType: 'star' };
	const savedScore = scoreTopics({ title: 'Sourdough for beginners', text: null }, [], buildTopicProfile([saved], NOW));
	const starredScore = scoreTopics({ title: 'Sourdough for beginners', text: null }, [], buildTopicProfile([starred], NOW));
	assert.ok(savedScore.learnedMatches.includes('sourdough'));
	assert.equal(savedScore.learnedBoost, starredScore.learnedBoost);
});

test('a plain read is not a topic signal', () => {
	const profile = buildTopicProfile([{ itemId: 'read-1', eventType: 'read', occurredAt: NOW,
		title: 'Sourdough for beginners', text: null }], NOW);
	assert.equal(profile.entries.size, 0);
});

test('skips lower a whole headline by at most 6, however many of its words were skipped', () => {
	const skips = Array.from({ length: 50 }, (_, index) => skip(index, 'Stealing Signals weekly fantasy football roundup'));
	const score = scoreTopics({ title: 'Stealing Signals weekly fantasy football roundup', text: null }, [], buildTopicProfile(skips, NOW));
	assert.ok(score.learnedBoost < -3, `many shared skipped words add up, got ${score.learnedBoost}`);
	assert.ok(score.learnedBoost >= -6, `but stay mild, got ${score.learnedBoost}`);
});

test('skips alone are not counted as learned evidence', () => {
	const profile = buildTopicProfile(Array.from({ length: 30 }, (_, index) => skip(index, `Crypto update ${index}`)), NOW);
	assert.equal(profile.evidenceCount, 0);
	const withStar = buildTopicProfile([...Array.from({ length: 30 }, (_, index) => skip(index, `Crypto update ${index}`)),
		{ itemId: 'starred', eventType: 'star', occurredAt: NOW, title: 'Sourdough', text: null }], NOW);
	assert.equal(withStar.evidenceCount, 1);
});

test('a faint leftover positive on a headline does not switch off its skip penalty', () => {
	const skips = Array.from({ length: 50 }, (_, index) => skip(index, 'Apple'));
	const fadedStar = { itemId: 'old-star', eventType: 'star', occurredAt: '2026-03-01T12:00:00.000Z',
		title: 'Weather notes', text: 'A long piece about weather patterns, rain, clouds, wind, fronts and forecasts over the year.' };
	const profile = buildTopicProfile([...skips, fadedStar], NOW);
	const plain = scoreTopics({ title: 'Apple', text: null }, [], profile);
	const withFaintMatch = scoreTopics({ title: 'Apple weather', text: null }, [], profile);
	assert.ok(plain.learnedBoost <= -2.5, `plain ${plain.learnedBoost}`);
	assert.ok(withFaintMatch.learnedBoost < -2, `a faint positive keeps most of the penalty, got ${withFaintMatch.learnedBoost}`);
});

test('many skipped headlines do not push starred topics out of the profile', () => {
	const skips = Array.from({ length: 300 }, (_, index) => skip(index, `Skipped zz${index}a zz${index}b zz${index}c zz${index}d`));
	const star = { itemId: 'starred', eventType: 'star', occurredAt: NOW, title: 'Notes',
		text: 'Sourdough fermentation explained with wild yeast. ' + Array.from({ length: 60 }, (_, index) => `detail${index}`).join(' ') };
	const profile = buildTopicProfile([...skips, star], NOW);
	assert.ok((profile.entries.get('sourdough')?.weight ?? 0) > 0, 'a starred body topic survives a flood of skipped headlines');
});

test('skips never read as topics the reader marked down', () => {
	const profile = buildTopicProfile(Array.from({ length: 20 }, (_, index) => skip(index, `Crypto ${index}`)), NOW);
	const score = scoreTopics({ title: 'Crypto', text: null }, [], profile);
	assert.ok(score.learnedBoost < 0);
	assert.deepEqual(score.learnedNegativeMatches, []);
});

test('URLs, email, tracking, and newsletter wrappers cannot teach topics', () => {
	const features = extractTopicFeatures({ title: 'Sourdough', text:
		'View this post on the web https://example.com/path?utm_source=crypto www.example.org me@domain.com Manage your preferences Unsubscribe' });
	assert.deepEqual([...features], ['sourdough']);
});

test('common words are discounted across a large pool without weakening explicit topics', () => {
	const profile = buildTopicProfile([{ itemId: 'like', eventType: 'star', occurredAt: NOW, title: 'Robot', text: null }], NOW);
	const pool = Array.from({ length: 100 }, () => ({ title: 'Robot' }));
	const ordinary = scoreTopics(pool[0], ['Robot'], profile);
	const common = scoreTopicPool(pool, ['Robot'], profile)[0];
	assert.ok(common.learnedBoost < ordinary.learnedBoost / 2);
	assert.equal(common.monitoredBoost, 40);
	assert.equal(scoreTopicPool([...pool.slice(0, 1), ...pool.slice(1).map(() => ({ title: 'Horses' }))], [], profile)[0].learnedBoost, ordinary.learnedBoost);
});

test('self exclusion preserves other articles contributing to saturated topics', () => {
	const events = ['a', 'b', 'c'].map(itemId => ({ itemId, eventType: 'star', title: 'Robots', text: null, occurredAt: NOW }));
	const score = scoreTopics({ title: 'Robots', itemId: 'a' }, [], buildTopicProfile(events, NOW));
	assert.equal(score.learnedBoost, scoreTopics({ title: 'Robots' }, [], buildTopicProfile(events.slice(1), NOW)).learnedBoost);
});

test('bare domains do not leave subdomains, queries or fragments in learned interests', () => {
	const features = extractTopicFeatures({ title: 'Robots', text: 'tech.substack.com?ref=abc x.y.example.org#fragment' });
	assert.deepEqual([...features], ['robot']);
});
