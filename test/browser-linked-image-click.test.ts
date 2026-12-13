import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { JSDOM } from 'jsdom';
import { linkedImageActsAsLink } from '../src/browser-app-client';

// jsdom neither loads nor lays out images, so each test states the size the
// picture has on screen.
function image(html: string, shown: { width: number; height: number; loaded?: boolean }) {
	const { window } = new JSDOM(`<!doctype html><body>${html}</body>`);
	const element = window.document.querySelector('img')!;
	const loaded = shown.loaded ?? true;
	Object.defineProperty(element, 'complete', { value: loaded });
	Object.defineProperty(element, 'naturalWidth', { value: loaded ? shown.width : 0 });
	element.getBoundingClientRect = () => ({ width: shown.width, height: shown.height }) as DOMRect;
	return element;
}

// The "Read guide" button of The Infatuation's "The Best Restaurants In Queens"
// (2026-12-13): a 360 by 96 picture whose only job is to carry the link.
const readGuideButton = '<a href="https://clicks.theinfatuation.com/f/a/guide" target="_blank"><img src="https://braze-images.com/appboy/communication/assets/image_assets/images/6abacc879b842e00852d58b0/original.png?1790626950" alt=""></a>';

test('a picture button inside a link is a link, not a picture to zoom', () => {
	assert.equal(linkedImageActsAsLink(image(readGuideButton, { width: 360, height: 96 })), true);
});

test('linked icons, badges and logos are links too', () => {
	const linked = '<a href="https://example.com/app"><img src="https://cdn.example/badge.png" alt="Download on the App Store"></a>';
	assert.equal(linkedImageActsAsLink(image(linked, { width: 36, height: 36 })), true, 'social icon');
	assert.equal(linkedImageActsAsLink(image(linked, { width: 107, height: 36 })), true, 'store badge');
	assert.equal(linkedImageActsAsLink(image(linked, { width: 300, height: 71 })), true, 'logo');
});

test('a wide, short button stays a link when a large asset fills a wide column', () => {
	assert.equal(linkedImageActsAsLink(image(readGuideButton, { width: 700, height: 187 })), true);
});

test('a linked photo or chart still opens the zoom view', () => {
	const photo = '<a href="https://substack.com/redirect/abc"><img src="https://substackcdn.com/image/fetch/w_1100/photo.jpeg" alt="Chart"></a>';
	assert.equal(linkedImageActsAsLink(image(photo, { width: 600, height: 400 })), false);
	assert.equal(linkedImageActsAsLink(image(photo, { width: 353, height: 235 })), false);
});

test('a small picture without a link is still a picture', () => {
	assert.equal(linkedImageActsAsLink(image('<p><img src="https://cdn.example/label.png" alt=""></p>', { width: 134, height: 8 })), false);
	assert.equal(linkedImageActsAsLink(image('<a><img src="https://cdn.example/label.png" alt=""></a>', { width: 134, height: 8 })), false, 'an anchor without an address is not a link');
});

test('a picture that has not loaded is not judged by its placeholder size', () => {
	assert.equal(linkedImageActsAsLink(image(readGuideButton, { width: 40, height: 18, loaded: false })), false);
	assert.equal(linkedImageActsAsLink(image(readGuideButton, { width: 0, height: 0 })), false);
});

test('anything that is not an element is ignored', () => {
	assert.equal(linkedImageActsAsLink(null), false);
	assert.equal(linkedImageActsAsLink({}), false);
});
