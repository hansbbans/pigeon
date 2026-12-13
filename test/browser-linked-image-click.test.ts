import * as assert from 'node:assert/strict';
import { test } from 'node:test';
import { JSDOM } from 'jsdom';
import { linkedImageActsAsLink } from '../src/browser-app-client';

// jsdom neither loads nor lays out images, so each test states the size of the
// picture file and the height it is drawn at. Drawn height defaults to the
// file's: the readers draw a picture at its own size unless the column is
// narrower. The iOS reader has the same rule; its test
// (aPictureButtonInsideALinkOpensItsLink...) taps the same kinds of picture.
function image(html: string, file: { width: number; height: number }, shownHeight = file.height, loaded = true) {
	const { window } = new JSDOM(`<!doctype html><body>${html}</body>`);
	const element = window.document.querySelector('img')!;
	Object.defineProperty(element, 'complete', { value: loaded });
	Object.defineProperty(element, 'naturalWidth', { value: loaded ? file.width : 0 });
	Object.defineProperty(element, 'naturalHeight', { value: loaded ? file.height : 0 });
	element.getBoundingClientRect = () => ({ width: (file.width * shownHeight) / file.height, height: shownHeight }) as DOMRect;
	return element;
}

// The "Read guide" button of The Infatuation's "The Best Restaurants In Queens"
// (2026-12-13): a 360 by 96 picture whose only job is to carry the link.
const readGuideButton = '<a href="https://clicks.theinfatuation.com/f/a/guide" target="_blank"><img src="https://braze-images.com/appboy/communication/assets/image_assets/images/6abacc879b842e00852d58b0/original.png?1790626950" alt=""></a>';
const linked = (attributes = '') => `<a href="https://example.com/somewhere"><img src="https://cdn.example/picture.png" alt="" ${attributes}></a>`;

test('a picture button inside a link is a link, not a picture to zoom', () => {
	assert.equal(linkedImageActsAsLink(image(readGuideButton, { width: 360, height: 96 })), true);
});

test('linked icons, badges and logos are links too', () => {
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 64, height: 64 })), true, 'social icon');
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 272, height: 81 }, 14)), true, 'store badge drawn small in a narrow column');
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 366, height: 80 }, 77)), true, 'a button at twice its intended size');
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 1000, height: 164 }, 58)), true, 'logo');
});

test('a linked photo or chart still opens the zoom view', () => {
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 1100, height: 733 }, 427)), false);
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 1100, height: 733 }, 235)), false, 'in a phone-width column');
});

test('a large picture squeezed small is still a picture', () => {
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 1456, height: 485 }, 118)), false, 'a wide chart in a phone-width column');
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 900, height: 280 }, 110)), false, 'a comic strip');
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 600, height: 400 }, 118)), false, 'one of two photos side by side');
});

test('a small file drawn larger than a button keeps the zoom view', () => {
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 144, height: 144 })), false, 'author photo');
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 320, height: 180 })), false, 'thumbnail');
});

test('the limits are 120 px drawn and 240 px of file height', () => {
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 300, height: 120 })), true);
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 300, height: 121 })), false);
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 600, height: 240 }, 120)), true);
	assert.equal(linkedImageActsAsLink(image(linked(), { width: 600, height: 241 }, 120)), false);
});

test('a picture with a srcset is not judged, because it reports a size scaled to the screen', () => {
	assert.equal(linkedImageActsAsLink(image(linked('srcset="https://cdn.example/chart.png 1456w"'), { width: 393, height: 131 }, 118)), false);
});

test('a small picture without a link is still a picture', () => {
	assert.equal(linkedImageActsAsLink(image('<p><img src="https://cdn.example/label.png" alt=""></p>', { width: 134, height: 8 })), false);
	assert.equal(linkedImageActsAsLink(image('<a><img src="https://cdn.example/label.png" alt=""></a>', { width: 134, height: 8 })), false, 'an anchor without an address is not a link');
});

test('a picture that has not loaded is not judged by its placeholder size', () => {
	assert.equal(linkedImageActsAsLink(image(readGuideButton, { width: 360, height: 96 }, 18, false)), false);
});

test('anything that is not an element is ignored', () => {
	assert.equal(linkedImageActsAsLink(null), false);
	assert.equal(linkedImageActsAsLink({}), false);
});
